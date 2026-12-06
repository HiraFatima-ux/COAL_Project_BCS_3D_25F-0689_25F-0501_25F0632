; ===============================================================================
;  SUPER MARIO ENGINE                                   EL2003 COAL - Fall 2026
;  A 16-bit side-scrolling platform game in x86 Real Mode assembly.
;
;  Assembler : NASM        nasm -f bin mario.asm -o MARIO.COM
;  Run in    : DOSBox 0.74-3 or later (set cycles=max, see MARIO.CONF)
;  Display   : VGA mode 13h (320x200x256), off-screen frame buffer
;  Input     : own INT 09h keyboard handler (key-state table)
;  Timing    : own INT 08h timer handler (PIT reprogrammed to ~30 Hz)
;
;  Calling convention
;    * parameters are pushed on the stack (left to right), callee cleans (RET n)
;    * every procedure preserves all registers except those it returns
;      (functions return their result in AX)
;    * DS = ES = CS everywhere except inside the drawing procedures, which
;      load ES with the frame-buffer segment and restore it before returning
;
;  Fixed point  : 8.8 velocities.  Positions are 16.8: a pair of words
;                 [fraction in high byte][whole pixels], see AddFixed.
; =============================================================================
        bits    16
        org     100h

; ------------------------------------------------------------------ constants
SCREEN_W        equ     320
SCREEN_H        equ     200
TILE_SIZE       equ     16
MAP_W           equ     60
MAP_H           equ     12
WORLD_W         equ     960
MAX_CAM         equ     640
HUD_H           equ     16
FB_PARAS        equ     0FA0h           ; 64000 bytes in paragraphs
TIMER_DIV       equ     39773           ; PIT divisor -> 29.9998 Hz (also the
                                        ; 16-bit accumulator step that chains
                                        ; the BIOS handler at 18.2 Hz)
TICKS_PER_SEC   equ     30

; colours (indices into our palette, see 'palette')
COL_SKY         equ     1
COL_RED         equ     2
COL_BLACK       equ     6
COL_WHITE       equ     7
COL_YELLOW      equ     8

; background colours (palette indices 16..29, loaded by SetPalette from bg_palette)
BG_SKY0         equ     16              ; 6 sky gradient bands: 16..21
BG_FAR_TOP      equ     22
BG_FAR_BODY     equ     23
BG_NEAR_TOP     equ     24
BG_NEAR_BODY    equ     25
BG_CLOUD        equ     26
BG_CLOUD2       equ     27
BG_SUN          equ     28
BG_GLOW         equ     29
CLOUD_COUNT     equ     5
HORIZON_Y       equ     160             ; top of the ground tiles

; scan codes
KEY_ESC         equ     01h
KEY_P           equ     19h
KEY_ENTER       equ     1Ch
KEY_LSHIFT      equ     2Ah
KEY_SPACE       equ     39h
KEY_LEFT        equ     4Bh
KEY_RIGHT       equ     4Dh
KEY_UP          equ     48h
KEY_DOWN        equ     50h
KEY_F1          equ     3Bh
KEY_F2          equ     3Ch
KEY_F3          equ     3Dh
KEY_F4          equ     3Eh

; game states (index into state_table)
ST_TITLE        equ     0
ST_PLAYING      equ     1
ST_PAUSED       equ     2
ST_DYING        equ     3
ST_LIFELOST     equ     4
ST_WINSEQ       equ     5
ST_LEVELDONE    equ     6
ST_GAMEOVER     equ     7
ST_EXIT         equ     8

; tile codes
TILE_SKY        equ     0
TILE_GROUND     equ     1
TILE_BRICK      equ     2
TILE_QCOIN      equ     3
TILE_QMUSH      equ     4
TILE_EMPTY      equ     5
TILE_STAIR      equ     10               ; last solid code (1..10 are solid)
TILE_COIN       equ     11
TILE_POLE_FIRST equ     12
TILE_POLE_LAST  equ     14

; physics (8.8 fixed point, per frame at 30 fps) - Appendix A.5
ACCEL           equ     0020h
FRICTION        equ     0010h
BRAKE           equ     0040h           ; opposite key: brakes faster than friction
WALK_MAX        equ     0180h
RUN_MAX         equ     0280h
GRAVITY         equ     0040h
JUMP_V          equ     0FA80h          ; -5.5
JUMP_CUT        equ     0FE00h          ; -2.0
MAX_FALL        equ     0400h
STOMP_BOUNCE    equ     0FD00h          ; -3.0
BOUNCE_HELD     equ     0FB00h          ; -5.0 (jump key held)
DEATH_HOP       equ     0FB00h          ; -5.0 -> about 48..50 pixels up
GOOMBA_SPD      equ     0080h
KOOPA_SPD       equ     00C0h
SHELL_SPD       equ     0300h
MUSH_SPD        equ     0100h

; game limits
START_LIVES     equ     3
MAX_LIVES       equ     99
LEVEL_TIME      equ     300
INVULN_FRAMES   equ     60              ; 2 seconds
FLAT_FRAMES     equ     30              ; flat Goomba, 1 second
GRACE_FRAMES    equ     8               ; shell kick grace
LIFELOST_FRAMES equ     60              ; 2 seconds
MAX_SCORE_HI    equ     000Fh           ; 999,999 = 000F423Fh
MAX_SCORE_LO    equ     423Fh

; entity records (enemy table, 16 bytes each)
E_TYPE          equ     0               ; db  0 free, 1 Goomba, 2 Koopa, 3 mushroom
E_STATE         equ     1               ; db  see EST_*
E_XL            equ     2               ; dw  x fraction (high byte)
E_X             equ     4               ; dw  x whole pixels (world)
E_YL            equ     6               ; dw  y fraction
E_Y             equ     8               ; dw  y whole pixels (top of sprite)
E_VX            equ     10              ; dw  signed 8.8
E_VY            equ     12              ; dw  signed 8.8
E_TIMER         equ     14              ; db  flat-Goomba timer
E_GRACE         equ     15              ; db  shell kick grace
E_SIZE          equ     16
ET_NONE         equ     0
ET_GOOMBA       equ     1
ET_KOOPA        equ     2
ET_MUSHROOM     equ     3
EST_IDLE        equ     0
EST_WALK        equ     1
EST_FLAT        equ     2
EST_SHELL       equ     3
EST_SLIDE       equ     4
ENEMY_SLOTS     equ     8
MUSH_SLOTS      equ     2
ENT_COUNT       equ     ENEMY_SLOTS + MUSH_SLOTS

; ------------------------------------------------------------------- macros
%macro PROC_ENTER 0                     ; procedure: preserves AX too
        push    bp
        mov     bp, sp
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
%endmacro

%macro PROC_LEAVE 1
        lea     sp, [bp-12]
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        pop     bp
%if %1 = 0
        ret
%else
        ret     %1
%endif
%endmacro

%macro FUNC_ENTER 0                     ; function: returns a value in AX
        push    bp
        mov     bp, sp
        push    bx
        push    cx
        push    dx
        push    si
        push    di
%endmacro

%macro FUNC_LEAVE 1
        lea     sp, [bp-10]
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     bp
%if %1 = 0
        ret
%else
        ret     %1
%endif
%endmacro

%macro TEXT 4                           ; x, y, string label, colour
        push    word %1
        push    word %2
        push    word %3
        push    word %4
        push    word 1
        call    DrawString
%endmacro

%macro TEXTBIG 5                        ; x, y, string label, colour, scale
        push    word %1
        push    word %2
        push    word %3
        push    word %4
        push    word %5
        call    DrawString
%endmacro

%macro NUM 6                            ; x, y, low word, high word, digits, colour
        push    word %1
        push    word %2
        push    word %3
        push    word %4
        push    word %5
        push    word %6
        call    DrawNumber
%endmacro

%macro RECT 5                           ; x, y, w, h, colour
        push    word %1
        push    word %2
        push    word %3
        push    word %4
        push    word %5
        call    FillRect
%endmacro

%macro SPRITE 4                         ; x, y, bitmap label, flags
        push    word %1
        push    word %2
        push    word %3
        push    word %4
        call    DrawSprite
%endmacro

%macro ENEMY 3                          ; type, tile column, tile row
        db      %1, EST_IDLE
        dw      0, (%2)*16, 0, (%3)*16, 0, 0
        db      0, 0
%endmacro

; =============================================================================
;  MODULE 1 - PROGRAM SKELETON, MEMORY, START-UP AND CLEAN EXIT
; =============================================================================
main:
        cld
        ; --- give back the memory we do not need, then allocate the frame
        ;     buffer as a second 64000-byte segment (INT 21h AH=4Ah / 48h)
        mov     bx, 1000h               ; keep 64 KB for code+data+stack
        mov     ah, 4Ah
        int     21h
        jc      .no_memory
        mov     bx, FB_PARAS
        mov     ah, 48h
        int     21h
        jc      .no_memory
        mov     [fb_seg], ax
        mov     bx, FB_PARAS            ; second buffer: cached background
        mov     ah, 48h
        int     21h
        jc      .no_memory
        mov     [bg_seg], ax
        jmp     short .memory_ok
.no_memory:
        mov     dx, msg_no_memory
        mov     ah, 09h
        int     21h
        mov     ax, 4C01h
        int     21h
.memory_ok:
        ; --- convert the ASCII art and the level text into palette / tile codes
        push    word colour_pairs
        call    BuildXlat
        push    word art_start
        push    word art_end - art_start
        call    TranslateBlock
        push    word tile_pairs
        call    BuildXlat
        push    word level_original
        push    word MAP_W * MAP_H
        call    TranslateBlock
        ; --- BIOS font, video mode 13h, palette
        call    GetBiosFont
        mov     ax, 0013h
        int     10h
        call    SetPalette
        ; --- hardware interrupts
        call    InstallHandlers
        mov     byte [state], ST_TITLE
        mov     ax, [tick_counter]
        mov     [last_tick], ax
        call    FlushKeys

.main_loop:
        call    WaitTick                ; step 1 of every frame
        xor     bh, bh
        mov     bl, [state]
        cmp     bl, ST_EXIT
        je      .quit
        shl     bx, 1
        call    word [state_table + bx] ; jump table indexed by the state
        inc     word [frame_cnt]
        jmp     .main_loop

.quit:
        call    RemoveHandlers          ; restores keyboard, timer and PIT
        mov     ax, 0003h               ; back to 80x25 text mode
        int     10h
        mov     ax, 4C00h               ; exit to DOS
        int     21h

; -----------------------------------------------------------------------------
; BuildXlat(pairs)  - clears xlat_tab and fills it from a list of
;                     (character, value) byte pairs ended by a zero byte.
; -----------------------------------------------------------------------------
BuildXlat:
        PROC_ENTER
        push    es
        push    cs
        pop     es
        mov     di, xlat_tab
        mov     cx, 256
        xor     al, al
        rep     stosb
        mov     si, [bp+4]
.next:  lodsb
        or      al, al
        jz      .done
        mov     bl, al
        xor     bh, bh
        lodsb
        mov     [xlat_tab + bx], al     ; based/indexed store
        jmp     .next
.done:  pop     es
        PROC_LEAVE 2

; -----------------------------------------------------------------------------
; TranslateBlock(addr, length) - translates every byte through xlat_tab (XLAT)
; -----------------------------------------------------------------------------
TranslateBlock:
        PROC_ENTER
        push    es
        push    cs
        pop     es
        mov     si, [bp+6]
        mov     di, si
        mov     cx, [bp+4]
        mov     bx, xlat_tab
.l:     lodsb
        xlat
        stosb
        loop    .l
        pop     es
        PROC_LEAVE 4

; -----------------------------------------------------------------------------
; GetBiosFont - asks the BIOS (INT 10h AX=1130h) for the ROM 8x8 font pointer
; -----------------------------------------------------------------------------
GetBiosFont:
        PROC_ENTER
        push    es
        push    bp
        mov     ax, 1130h
        mov     bh, 03h
        int     10h
        mov     ax, bp
        mov     dx, es
        pop     bp
        pop     es
        mov     [font_off], ax
        mov     [font_seg], dx
        PROC_LEAVE 0

; -----------------------------------------------------------------------------
; SetPalette - loads our 16 colours into the VGA DAC (INT 10h AX=1012h)
; -----------------------------------------------------------------------------
SetPalette:
        PROC_ENTER
        push    es
        push    cs
        pop     es
        mov     dx, palette
        xor     bx, bx
        mov     cx, 16
        mov     ax, 1012h
        int     10h
        mov     dx, bg_palette          ; extra colours 16..31 for the background
        mov     bx, 16
        mov     cx, 16
        mov     ax, 1012h
        int     10h
        pop     es
        PROC_LEAVE 0

; =============================================================================
;  MODULES 7 and 8 - KEYBOARD AND TIMER INTERRUPT HANDLERS
; =============================================================================
; InstallHandlers - save old INT 09h / INT 08h vectors, install ours and set
;                   the PIT to about 30 Hz.
InstallHandlers:
        PROC_ENTER
        push    es
        mov     ax, 3509h               ; get vector 09h -> ES:BX
        int     21h
        mov     [old_kbd], bx
        mov     [old_kbd+2], es
        mov     ax, 3508h               ; get vector 08h
        int     21h
        mov     [old_timer], bx
        mov     [old_timer+2], es
        pop     es
        mov     dx, KeyboardISR
        mov     ax, 2509h               ; set vector 09h -> DS:DX
        int     21h
        mov     dx, TimerISR
        mov     ax, 2508h
        int     21h
        cli
        mov     al, 36h                 ; channel 0, lo/hi byte, mode 3
        out     43h, al
        mov     ax, TIMER_DIV
        out     40h, al
        mov     al, ah
        out     40h, al
        sti
        PROC_LEAVE 0

; RemoveHandlers - the one and only exit path: restores PIT rate and vectors.
RemoveHandlers:
        PROC_ENTER
        cli
        mov     al, 36h
        out     43h, al
        xor     al, al                  ; divisor 0 = 65536 = 18.2 Hz
        out     40h, al
        out     40h, al
        sti
        push    ds
        lds     dx, [old_timer]
        mov     ax, 2508h
        int     21h
        pop     ds
        push    ds
        lds     dx, [old_kbd]
        mov     ax, 2509h
        int     21h
        pop     ds
        PROC_LEAVE 0

; -----------------------------------------------------------------------------
; KeyboardISR (INT 09h)
;   Reads the scan code from port 60h, keeps a 128-byte table of held keys and
;   a second table of 'new key press' events, ignores the E0h prefix and the
;   fake shift codes that go with it, sends EOI and returns with IRET.
; -----------------------------------------------------------------------------
KeyboardISR:
        push    ax
        push    bx
        push    ds
        push    cs
        pop     ds
        in      al, 60h
        cmp     al, 0E0h                ; extended prefix: remember, ignore
        je      .prefix
        cmp     al, 0E1h
        je      .prefix
        mov     ah, [kb_ext]
        mov     byte [kb_ext], 0
        mov     bl, al
        and     bl, 7Fh                 ; key number without the release bit
        xor     bh, bh
        or      ah, ah
        jz      .real_key
        cmp     bl, 2Ah                 ; fake shift that follows E0h
        je      .done
        cmp     bl, 36h
        je      .done
.real_key:
        test    al, 80h
        jnz     .release
        cmp     byte [key_state + bx], 0
        jne     .done                   ; typematic repeat: not a new press
        mov     byte [key_state + bx], 1
        mov     byte [key_hit + bx], 1
        jmp     short .done
.release:
        mov     byte [key_state + bx], 0
        jmp     short .done
.prefix:
        mov     byte [kb_ext], 1
.done:
        mov     al, 20h                 ; end of interrupt
        out     20h, al
        pop     ds
        pop     bx
        pop     ax
        iret

; -----------------------------------------------------------------------------
; TimerISR (INT 08h)
;   Counts ticks for the game and chains to the original BIOS handler at its
;   normal 18.2 Hz rate (16-bit accumulator), so the DOS clock stays correct.
; -----------------------------------------------------------------------------
TimerISR:
        push    ax
        push    ds
        push    cs
        pop     ds
        inc     word [tick_counter]
        mov     ax, [tick_acc]
        add     ax, TIMER_DIV
        mov     [tick_acc], ax
        jc      .chain
        mov     al, 20h                 ; not a BIOS tick: do the EOI ourselves
        out     20h, al
        pop     ds
        pop     ax
        iret
.chain:
        pop     ds
        pop     ax
        jmp     far [cs:old_timer]      ; BIOS handler does EOI and IRET

; WaitTick - waits until the tick counter changes; sets tick_delta
WaitTick:
        PROC_ENTER
.wait:  mov     ax, [tick_counter]
        cmp     ax, [last_tick]
        je      .wait
        mov     bx, ax
        sub     bx, [last_tick]
        mov     [tick_delta], bx
        mov     [last_tick], ax
        PROC_LEAVE 0

; ConsumeKey(scan) -> AX = 1 if the key was newly pressed since the last call
ConsumeKey:
        FUNC_ENTER
        mov     bx, [bp+4]
        xor     ax, ax
        cmp     byte [key_hit + bx], 0
        je      .no
        mov     byte [key_hit + bx], 0
        mov     ax, 1
.no:    FUNC_LEAVE 2

; FlushKeys - forget all pending key presses
FlushKeys:
        PROC_ENTER
        push    es
        push    cs
        pop     es
        mov     di, key_hit
        mov     cx, 128
        xor     al, al
        rep     stosb
        pop     es
        PROC_LEAVE 0

; =============================================================================
;  MODULES 2, 4, 5 - VIDEO, SPRITES, FRAME BUFFER
;  All drawing goes into the off-screen frame buffer (segment [fb_seg]).
; =============================================================================

; PutPixel(x, y, colour)
;   offset = y*320 + x  computed with shifts (y*256 + y*64 + x)
PutPixel:
        PROC_ENTER
        mov     ax, [bp+8]              ; x
        cmp     ax, SCREEN_W
        jae     .out                    ; unsigned: also rejects negatives
        mov     bx, [bp+6]              ; y
        cmp     bx, SCREEN_H
        jae     .out
        mov     di, bx
        shl     di, 8
        shl     bx, 6
        add     di, bx
        add     di, ax
        push    es
        mov     es, [fb_seg]
        mov     al, [bp+4]
        mov     [es:di], al
        pop     es
.out:   PROC_LEAVE 6

; FillRect(x, y, w, h, colour) - clipped to the right and bottom edges
FillRect:
        PROC_ENTER
        mov     ax, [bp+10]             ; y
        mov     di, ax
        shl     di, 8
        shl     ax, 6
        add     di, ax
        add     di, [bp+12]             ; + x
        mov     ax, [bp+8]              ; w
        mov     bx, [bp+12]
        add     bx, ax
        cmp     bx, SCREEN_W
        jbe     .w_ok
        mov     ax, SCREEN_W
        sub     ax, [bp+12]
.w_ok:  mov     dx, ax                  ; dx = clipped width
        mov     cx, [bp+6]              ; h
        mov     bx, [bp+10]
        add     bx, cx
        cmp     bx, SCREEN_H
        jbe     .h_ok
        mov     cx, SCREEN_H
        sub     cx, [bp+10]
.h_ok:  jcxz    .done
        or      dx, dx
        jz      .done
        push    es
        mov     es, [fb_seg]
        mov     al, [bp+4]
        mov     bx, SCREEN_W
        sub     bx, dx                  ; distance to next row start
.row:   push    cx
        mov     cx, dx
        rep     stosb
        pop     cx
        add     di, bx
        loop    .row
        pop     es
.done:  PROC_LEAVE 10

; =============================================================================
;  BACKGROUND - gradient sky, sun, drifting clouds, two parallax hill layers
; =============================================================================
; HSpan(x, y, w, colour) - horizontal line, x may be negative, clipped both sides
HSpan:
        PROC_ENTER
        push    es
        mov     ax, [bp+10]             ; x
        mov     cx, [bp+6]              ; w
        cmp     ax, 0
        jge     .lok
        add     cx, ax                  ; cut the part left of the screen
        xor     ax, ax
.lok:   mov     dx, SCREEN_W
        sub     dx, ax                  ; room to the right edge
        cmp     cx, dx
        jle     .rok
        mov     cx, dx
.rok:   cmp     cx, 0
        jle     .done
        mov     bx, [bp+8]              ; y
        cmp     bx, SCREEN_H
        jae     .done
        mov     di, bx
        shl     di, 8
        shl     bx, 6
        add     di, bx
        add     di, ax
        mov     es, [fb_seg]
        mov     al, [bp+4]
        rep     stosb
.done:  pop     es
        PROC_LEAVE 8

; DrawCloudAt(x, y) - one cloud built from the rows of cloud_shape
DrawCloudAt:
        PROC_ENTER
        mov     si, cloud_shape
.row:   xor     ah, ah
        mov     al, [si]
        cmp     al, 0FFh                ; end marker
        je      .done
        add     ax, [bp+6]              ; x + column offset
        push    ax
        xor     ah, ah
        mov     al, [si+1]
        add     ax, [bp+4]              ; y + row offset
        push    ax
        xor     ah, ah
        mov     al, [si+2]              ; width
        push    ax
        xor     ah, ah
        mov     al, [si+3]              ; colour
        push    ax
        call    HSpan
        add     si, 4
        jmp     short .row
.done:  PROC_LEAVE 4

; DrawClouds(camera) - clouds repeat every 512 pixels, move slowly with the
;                      camera (1/8 speed) and drift a little by themselves
DrawClouds:
        PROC_ENTER
        mov     ax, [bp+4]
        shr     ax, 3
        mov     dx, [frame_cnt]
        shr     dx, 4
        add     ax, dx                  ; ax = scroll amount
        mov     si, cloud_tab
        mov     cx, CLOUD_COUNT
.next:  mov     bx, [si]                ; base x of this cloud
        sub     bx, ax
        and     bx, 511
        sub     bx, 80                  ; -80 .. 431
        cmp     bx, SCREEN_W
        jge     .skip
        push    bx
        push    word [si+2]             ; y
        call    DrawCloudAt
.skip:  add     si, 4
        loop    .next
        PROC_LEAVE 2

; DrawSun - an octagon with a soft glow behind it (fixed on the screen)
DrawSun:
        PROC_ENTER
        RECT    255, 24, 14, 2, BG_GLOW
        RECT    252, 26, 20, 2, BG_GLOW
        RECT    249, 28, 26, 2, BG_GLOW
        RECT    247, 30, 30, 16, BG_GLOW
        RECT    249, 46, 26, 2, BG_GLOW
        RECT    252, 48, 20, 2, BG_GLOW
        RECT    255, 50, 14, 2, BG_GLOW
        RECT    257, 28, 10, 2, BG_SUN
        RECT    254, 30, 16, 2, BG_SUN
        RECT    251, 32, 22, 12, BG_SUN
        RECT    254, 44, 16, 2, BG_SUN
        RECT    257, 46, 10, 2, BG_SUN
        PROC_LEAVE 0

; DrawHills(offset, kind) - one layer of rolling hills standing on HORIZON_Y.
;   offset = scroll amount, kind 0 = far layer (tall, hazy), 1 = near layer.
;   The height of each screen column comes from hill_curve (smooth ramp 0..31)
;   mirrored into a wave, plus a second smaller wave for variety.
DrawHills:
        PROC_ENTER
        push    es
        mov     es, [fb_seg]
        xor     si, si                  ; si = screen column
.col:   mov     bx, si
        add     bx, [bp+6]              ; bx = world x of this column
        cmp     word [bp+4], 0
        jne     .near
        mov     ax, bx                  ; ---- far layer
        and     ax, 127
        cmp     ax, 63
        jbe     .f1
        mov     dx, 127
        sub     dx, ax
        mov     ax, dx                  ; mirror: 0..63..0
.f1:    mov     di, ax
        mov     al, [hill_curve + di]   ; 0..31
        xor     ah, ah
        mov     cx, ax
        mov     ax, bx
        add     ax, 17
        and     ax, 31
        cmp     ax, 15
        jbe     .f2
        mov     dx, 31
        sub     dx, ax
        mov     ax, dx                  ; 0..15..0
.f2:    shl     ax, 2                   ; 0..60
        mov     di, ax
        mov     al, [hill_curve + di]
        xor     ah, ah
        shr     ax, 1                   ; 0..15
        add     cx, ax
        add     cx, 22                  ; height 22..68
        mov     dl, BG_FAR_TOP
        mov     dh, BG_FAR_BODY
        jmp     short .draw
.near:  mov     ax, bx                  ; ---- near layer
        and     ax, 255
        cmp     ax, 127
        jbe     .n1
        mov     dx, 255
        sub     dx, ax
        mov     ax, dx                  ; mirror: 0..127..0
.n1:    shr     ax, 1                   ; 0..63
        mov     di, ax
        mov     al, [hill_curve + di]   ; 0..31
        xor     ah, ah
        mov     cx, ax
        mov     ax, bx
        add     ax, 9
        and     ax, 63
        cmp     ax, 31
        jbe     .n2
        mov     dx, 63
        sub     dx, ax
        mov     ax, dx                  ; 0..31..0
.n2:    shl     ax, 1                   ; 0..62
        mov     di, ax
        mov     al, [hill_curve + di]
        xor     ah, ah
        shr     ax, 1                   ; 0..15
        add     cx, ax
        add     cx, 10                  ; height 10..56
        mov     dl, BG_NEAR_TOP
        mov     dh, BG_NEAR_BODY
.draw:  mov     ax, HORIZON_Y           ; di = (HORIZON_Y - height) * 320 + column
        sub     ax, cx
        mov     di, ax
        shl     di, 8
        shl     ax, 6
        add     di, ax
        add     di, si
        mov     al, dl
        mov     ah, dl
        mov     [es:di], ax             ; bright edge on top (2 pixels)
        add     di, SCREEN_W
        dec     cx
        jz      .next
        mov     al, dh
        mov     ah, dh
.fill:  mov     [es:di], ax             ; body, 2 pixels per write
        add     di, SCREEN_W
        loop    .fill
.next:  add     si, 2                   ; hills are drawn 2 columns at a time
        cmp     si, SCREEN_W
        jb      .col
        pop     es
        PROC_LEAVE 4

; PaintBackground(camera) - paints sky, sun, clouds and hills into [fb_seg]
PaintBackground:
        PROC_ENTER
        push    es
        mov     es, [fb_seg]
        xor     di, di
        cld
        mov     al, BG_SKY0
        mov     cx, 5
.band:  mov     ah, al                  ; 5 bands of 34 rows ...
        push    cx
        mov     cx, 34 * 160
        rep     stosw
        pop     cx
        inc     al
        loop    .band
        mov     ah, al
        mov     cx, 30 * 160            ; ... and the last band of 30 rows
        rep     stosw
        pop     es
        call    DrawSun
        push    word [bp+4]
        call    DrawClouds
        mov     ax, [bp+4]
        shr     ax, 2                   ; far hills: 1/4 camera speed
        push    ax
        push    word 0
        call    DrawHills
        mov     ax, [bp+4]
        shr     ax, 1                   ; near hills: 1/2 camera speed
        push    ax
        push    word 1
        call    DrawHills
        PROC_LEAVE 2

; DrawBackground(camera) - replaces ClearFrame.  The background is painted into
;   a second buffer (bg_seg) only when the scroll position has changed; every
;   frame it is then copied with one REP MOVSW, which costs the same as the old
;   ClearFrame.  PaintBackground draws into [fb_seg], so we swap the two
;   segments while painting and swap them back afterwards.
DrawBackground:
        PROC_ENTER
        mov     ax, [bp+4]
        shr     ax, 1                   ; key 1: hill position (finest step)
        mov     dx, [bp+4]
        shr     dx, 3
        mov     cx, [frame_cnt]
        shr     cx, 4
        add     dx, cx                  ; key 2: cloud position
        cmp     ax, [bg_key1]
        jne     .paint
        cmp     dx, [bg_key2]
        je      .blit
.paint: mov     [bg_key1], ax
        mov     [bg_key2], dx
        push    word [fb_seg]           ; save the real frame buffer segment
        mov     ax, [bg_seg]
        mov     [fb_seg], ax            ; paint into the background buffer
        push    word [bp+4]
        call    PaintBackground
        pop     word [fb_seg]           ; restore
.blit:  push    ds
        push    es
        mov     es, [fb_seg]            ; load ES first: after DS changes, [fb_seg]
        mov     ax, [bg_seg]            ; would be read from the wrong segment
        mov     ds, ax
        xor     si, si
        xor     di, di
        mov     cx, 32000
        cld
        rep     movsw
        pop     es
        pop     ds
        PROC_LEAVE 2

; ClearFrame - block fill of the whole frame buffer with the sky colour
ClearFrame:
        PROC_ENTER
        push    es
        mov     es, [fb_seg]
        xor     di, di
        mov     ax, (COL_SKY << 8) | COL_SKY
        mov     cx, 32000
        rep     stosw
        pop     es
        PROC_LEAVE 0

; Present - copy the frame buffer to video memory (A000h) with one REP MOVSW
Present:
        PROC_ENTER
        mov     dx, 3DAh                ; wait for vertical retrace: no tearing
.w1:    in      al, dx
        test    al, 08h
        jnz     .w1
.w2:    in      al, dx
        test    al, 08h
        jz      .w2
        push    ds
        push    es
        mov     ax, [fb_seg]
        mov     ds, ax
        mov     ax, 0A000h
        mov     es, ax
        xor     si, si
        xor     di, di
        mov     cx, 32000
        rep     movsw
        pop     es
        pop     ds
        PROC_LEAVE 0
shl     si, 1
push    word[stomp_table + si]
call    AddScore
jmp     short.chain
.oneup : call    AddLife
.chain : inc     word[mario_chain]
mov     word[mario_ground], 0
mov     ax, STOMP_BOUNCE
cmp     byte[key_state + KEY_SPACE], 0
je.bounce
mov     ax, BOUNCE_HELD; jump key held = higher bounce
.bounce:
mov[mario_vy], ax
PROC_LEAVE 2

; HurtMario - Super Mario shrinks(2 s invulnerable), Small Mario dies
HurtMario :
PROC_ENTER
cmp     word[mario_hp], 2
jb.die
mov     word[mario_hp], 1
mov     word[mario_form], 0
add     word[mario_y], 16; feet stay where they are
mov     word[mario_h], 16
mov     word[mario_invuln], INVULN_FRAMES
jmp     short.out
.die:   mov     word[mario_dead], 1
.out : PROC_LEAVE 0

; ResolveEntities - Mario against enemies, shells and mushrooms(step 5)
ResolveEntities:
PROC_ENTER
mov     si, enemies
mov     cx, ENT_COUNT
.loop : cmp     byte[si + E_TYPE], ET_NONE
jne     ..@sk10
jmp.next
..@sk10:
mov     ax, [mario_x]; entity rectangle overlap test
add     ax, 2
push    ax
push    word[mario_y]
push    word 12
push    word[mario_h]
mov     ax, [si + E_X]
add     ax, 2
push    ax
push    word[si + E_Y]
push    word 12
push    word 16
call    RectOverlap
or ax, ax
jnz     ..@sk11
jmp.next
..@sk11:
cmp     byte[si + E_TYPE], ET_MUSHROOM
je.mushroom
cmp     byte[si + E_STATE], EST_WALK
jae     ..@sk12; still idle(off screen)
jmp.next
..@sk12:
cmp     byte[si + E_STATE], EST_FLAT
jne     ..@sk13
jmp.next
..@sk13:
cmp     byte[si + E_STATE], EST_SHELL
jb.live
cmp     byte[si + E_GRACE], 0; shells ignore Mario right after a kick
jne.next
cmp     byte[si + E_STATE], EST_SHELL
je.kick
.live:  cmp     word[mario_vy], 0; stomp: falling and feet were high
jle.no_stomp
mov     ax, [si + E_Y]
add     ax, 8
cmp[mario_prev_feet], ax
jg.no_stomp
push    si
call    StompEntity
jmp     short.next
.no_stomp:
cmp     word[mario_invuln], 0
jne.next; blinking: contact does nothing
call    HurtMario
jmp     short.next
.kick : push    word 400; touch a stationary shell : kick it
call    AddScore
mov     byte[si + E_STATE], EST_SLIDE
mov     byte[si + E_GRACE], GRACE_FRAMES
mov     ax, [si + E_X]
cmp     ax, [mario_x]
jl.kick_left; shell is left of Mario : slides left
mov     word[si + E_VX], SHELL_SPD
jmp     short.next
.kick_left :
    mov     word[si + E_VX], -SHELL_SPD
    jmp     short.next
    .mushroom :
    push    word 1000
    call    AddScore
    mov     byte[si + E_TYPE], ET_NONE
    cmp     word[mario_hp], 2
    jae.next; already Super : points only
    mov     word[mario_hp], 2
    mov     word[mario_form], 1
    sub     word[mario_y], 16; keep the feet fixed
    mov     word[mario_h], 32
    .next:  add     si, E_SIZE
    dec     cx
    jz      ..@sk14
    jmp.loop
    ..@sk14:
PROC_LEAVE 0

; ============================================================================ =
;  RENDERING(frame steps 9 and 10)
; ============================================================================ =
; DrawMap(camera) - 21 columns starting at camera / 16, shifted by camera mod 16
DrawMap:
PROC_ENTER
mov     ax, [bp + 4]
mov     dx, ax
shr     ax, 4; first column
and dx, 15; pixel offset of that column
mov     di, ax; di = world column
xor si, si; si = screen column 0..20
.col:   cmp     di, MAP_W
jae.done
mov     bx, work_map + MAP_W; start at row 1 (row 0 is the HUD)
add     bx, di
mov     cx, 1; cx = row
.row:   mov     al, [bx]
or al, al
jz.skip; sky is already in the buffer
mov     ax, si
shl     ax, 4
sub     ax, dx
push    ax
mov     ax, cx
shl     ax, 4
push    ax
xor ah, ah
mov     al, [bx]
push    ax
call    DrawTile
.skip:  add     bx, MAP_W
inc     cx
cmp     cx, MAP_H
jb.row
inc     si
inc     di
cmp     si, 21
jb.col
.done:  PROC_LEAVE 2

; DrawEntities(camera)
DrawEntities:
PROC_ENTER
mov     si, enemies
mov     cx, ENT_COUNT
.loop : cmp     byte[si + E_TYPE], ET_NONE
je.next
mov     ax, [si + E_X]
sub     ax, [bp + 4]
cmp     ax, -16
jle.next
cmp     ax, SCREEN_W
jge.next
push    ax
push    word[si + E_Y]
xor dx, dx
mov     al, [si + E_TYPE]
cmp     al, ET_MUSHROOM
jne.not_m
mov     bx, spr_mushroom
jmp     short.draw
.not_m: cmp     al, ET_GOOMBA
jne.koopa
mov     bx, spr_goomba
cmp     byte[si + E_STATE], EST_FLAT
jne.g_anim
mov     bx, spr_goomba_flat
jmp     short.draw
.g_anim:
test    word[frame_cnt], 8; walking animation = mirror
jz.draw
mov     dx, 1
jmp     short.draw
.koopa: cmp     byte[si + E_STATE], EST_SHELL
jb.k_walk
mov     bx, spr_shell
jmp     short.draw
.k_walk :
    mov     bx, spr_koopa
    cmp     word[si + E_VX], 0
    jge.draw
    mov     dx, 1
    .draw : push    bx
    push    dx
    call    DrawSprite
    .next : add     si, E_SIZE
    dec     cx
    jnz.loop
    PROC_LEAVE 2

    ; DrawEffects(camera) - the coin that pops out of a "?" block
    DrawEffects :
PROC_ENTER
cmp     word[pop_timer], 0
je.out
mov     ax, [pop_x]
sub     ax, [bp + 4]
push    ax
push    word[pop_y]
push    word spr_coin
push    word 0
call    DrawSprite
.out:   PROC_LEAVE 2

; DrawMario(camera) - pose, form, facing and blinking
DrawMario :
PROC_ENTER
cmp     word[mario_invuln], 0
je.show
test    word[frame_cnt], 1; blink: only every second frame
jnz.out
.show : mov     ax, [mario_x]
sub     ax, [bp + 4]
push    ax
push    word[mario_y]
xor bx, bx; pose: 0 stand
cmp     word[mario_ground], 0
jne.ground
mov     bx, 6; jump
jmp     short.pose
.ground:
cmp     word[mario_vx], 0
je.pose
mov     bx, 2; run frame 1
test    word[mario_anim], 4
jz.pose
mov     bx, 4; run frame 2
.pose:  cmp     word[mario_form], 0
jne.super
push    word[small_sprites + bx]
xor ax, ax
jmp     short.flags
.super : push    word[super_sprites + bx]
mov     ax, 2; tall
.flags: cmp     word[mario_facing], 0
jne.go
or ax, 1; mirrored when facing left
.go:    push    ax
call    DrawSprite
.out : PROC_LEAVE 2

; DrawHud - the top 16 - pixel strip and the black bottom strip
DrawHud :
PROC_ENTER
RECT    0, 0, SCREEN_W, HUD_H, COL_BLACK
RECT    0, 192, SCREEN_W, 8, COL_BLACK
TEXT    8, 0, str_score, COL_YELLOW
NUM     8, 8, [score_lo], [score_hi], 6, COL_WHITE
TEXT    72, 0, str_coins, COL_YELLOW
TEXT    72, 8, str_x, COL_WHITE
NUM     80, 8, [coins], 0, 2, COL_WHITE
TEXT    128, 0, str_world, COL_YELLOW
TEXT    128, 8, str_world_val, COL_WHITE
TEXT    184, 0, str_time, COL_YELLOW
mov     bx, COL_WHITE
cmp     word[time_left], 100; hurry: blink red below 100
jge.col
test    word[frame_cnt], 8
jz.col
mov     bx, COL_RED
.col : NUM     184, 8, [time_left], 0, 3, bx
TEXT    232, 0, str_lives, COL_YELLOW
TEXT    232, 8, str_x, COL_WHITE
NUM     240, 8, [lives], 0, 2, COL_WHITE
SPRITE  278, 0, spr_heart_full, 0
mov     ax, spr_heart_empty
cmp     word[mario_hp], 2
jb.h2
mov     ax, spr_heart_full
.h2:    push    word 296
push    word 0
push    ax
push    word 0
call    DrawSprite
PROC_LEAVE 0

; RenderGame(camera) - frame step 9
RenderGame:
PROC_ENTER
push    word[bp + 4]
call    DrawBackground
push    word[bp + 4]
call    DrawMap
push    word[bp + 4]
call    DrawEffects
push    word[bp + 4]
call    DrawEntities
push    word[bp + 4]
call    DrawMario
call    DrawHud
PROC_LEAVE 2

; ============================================================================ =
;  MODULES 14 / 15 - RESET, GAME STATES AND SCREENS
; ============================================================================ =
; ResetLevel - map, enemies, mushrooms, clock, camera and Mario
ResetLevel :
PROC_ENTER
push    es
push    cs
pop     es
cld
mov     si, level_original; original map->working map
mov     di, work_map
mov     cx, MAP_W* MAP_H
rep     movsb
mov     si, enemy_init; enemy start table->live table
mov     di, enemies
mov     cx, ENEMY_SLOTS* E_SIZE
rep     movsb
mov     cx, MUSH_SLOTS* E_SIZE; mushroom slots empty
xor al, al
rep     stosb
pop     es
mov     word[mario_xl], 0
mov     word[mario_x], 32
mov     word[mario_yl], 0
mov     word[mario_y], 144
mov     word[mario_vx], 0
mov     word[mario_vy], 0
mov     word[mario_h], 16
mov     word[mario_hp], 1
mov     word[mario_form], 0
mov     word[mario_ground], 1
mov     word[mario_facing], 1
mov     word[mario_invuln], 0
mov     word[mario_chain], 0
mov     word[mario_anim], 0
mov     word[mario_dead], 0
mov     word[mario_prev_feet], 160
mov     word[camera_x], 0
mov     word[time_left], LEVEL_TIME
mov     word[clock_acc], 0
mov     word[pole_hit], 0
mov     word[pop_timer], 0
mov     word[death_timer], 0
call    FlushKeys
PROC_LEAVE 0

; NewGame - score, coins, lives and a fresh level
NewGame :
PROC_ENTER
mov     word[score_lo], 0
mov     word[score_hi], 0
mov     word[coins], 0
mov     word[lives], START_LIVES
call    ResetLevel
PROC_LEAVE 0

; ----------------------------------------------------------------TITLE
StateTitle :
PROC_ENTER
cmp     byte[key_state + KEY_F1], 0; F1 held : colour test(module 2)
je.normal
call    ColourTest
call    Present
jmp.out
.normal :
    push    word KEY_UP
    call    ConsumeKey
    or ax, ax
    jz.no_up
    mov     byte[title_sel], 0
    .no_up: push    word KEY_DOWN
    call    ConsumeKey
    or ax, ax
    jz.no_down
    mov     byte[title_sel], 1
    .no_down :
    push    word KEY_ESC
    call    ConsumeKey
    or ax, ax
    jz.no_esc
    mov     byte[state], ST_EXIT
    jmp.out
    .no_esc:
push    word KEY_ENTER
call    ConsumeKey
or ax, ax
jz.draw
cmp     byte[title_sel], 0
jne.exit
call    NewGame
mov     byte[state], ST_PLAYING
jmp.out
.exit:  mov     byte[state], ST_EXIT
jmp.out
.draw : push    word[frame_cnt]
call    DrawBackground
xor si, si
.ground :
    mov     ax, si
    shl     ax, 4
    push    ax
    push    word 128
    push    word TILE_GROUND
    call    DrawTile
    mov     ax, si
    shl     ax, 4
    push    ax
    push    word 144
    push    word TILE_GROUND
    call    DrawTile
    inc     si
    cmp     si, 20
    jb.ground
    RECT    0, 160, SCREEN_W, 40, COL_BLACK
    SPRITE  56, 112, spr_small_stand, 0
    SPRITE  248, 112, spr_goomba, 0
    SPRITE  200, 112, spr_koopa, 1
    TEXTBIG 30, 18, str_title1, COL_BLACK, 3
    TEXTBIG 28, 16, str_title1, COL_RED, 3
    TEXTBIG 90, 46, str_title2, COL_BLACK, 3
    TEXTBIG 88, 44, str_title2, COL_YELLOW, 3
    TEXT    120, 84, str_start, COL_BLACK
    TEXT    120, 100, str_exit, COL_BLACK
    mov     ax, 84
    cmp     byte[title_sel], 0
    je.mark
    mov     ax, 100
    .mark:  push    word 104
    push    ax
    push    word str_arrow
    push    word COL_RED
    push    word 1
    call    DrawString
    TEXT    56, 164, str_course, COL_WHITE
    TEXT    40, 176, str_team, COL_YELLOW
    call    Present
    .out:   PROC_LEAVE 0

    ; --------------------------------------------------------------PLAYING
    StatePlaying :
PROC_ENTER
push    word KEY_P
call    ConsumeKey
or ax, ax
jz.no_pause
mov     byte[state], ST_PAUSED
RECT    96, 80, 128, 40, COL_BLACK
TEXTBIG 112, 92, str_paused, COL_WHITE, 2
call    Present
jmp.out
.no_pause:
push    word KEY_ESC
call    ConsumeKey
or ax, ax
jz.no_esc
mov     byte[state], ST_TITLE
call    FlushKeys
jmp.out
.no_esc:
call    DebugKeys
call    UpdateMario; 3
call    UpdateEnemies; 4
call    ResolveEntities; 5
call    ScanTiles
; 6. clock(from real timer ticks), invulnerability, coin pop
mov     ax, [tick_delta]
add[clock_acc], ax
.clock: cmp     word[clock_acc], TICKS_PER_SEC
jb.inv
sub     word[clock_acc], TICKS_PER_SEC
cmp     word[time_left], 0
je.clock
dec     word[time_left]
jmp     short.clock
.inv:   cmp     word[mario_invuln], 0
je.pop
dec     word[mario_invuln]
.pop : cmp     word[pop_timer], 0
je.checks
dec     word[pop_timer]
sub     word[pop_y], 3
.checks :
    ; 7. death and flag pole
    cmp     word[mario_dead], 0
    jne.hop
    cmp     word[time_left], 0
    je.hop
    cmp     word[mario_y], 192; pit: top of Mario below the map
    jge.pit
    cmp     word[pole_hit], 0
    jne.win
    jmp     short.camera
    .hop : mov     word[mario_vy], DEATH_HOP
    jmp     short.die
    .pit : cmp     word[mario_vy], 0
    jge.die
    mov     word[mario_vy], 0
    .die : mov     word[mario_vx], 0
    mov     word[mario_ground], 0
    mov     word[mario_invuln], 0
    mov     word[death_timer], 0
    mov     byte[state], ST_DYING
    jmp     short.camera
    .win:   call    StartWin
    .camera :
    call    UpdateCamera; 8
    push    word[camera_x]
    call    RenderGame; 9
    call    Present; 10
    .out:   PROC_LEAVE 0

    ; DebugKeys(listed in the README) : F1 time = 5s, F2 coins = 99, F3 Super, F4 skip
    DebugKeys :
PROC_ENTER
push    word KEY_F1
call    ConsumeKey
or ax, ax
jz.f2
mov     word[time_left], 5
mov     word[clock_acc], 0
.f2:    push    word KEY_F2
call    ConsumeKey
or ax, ax
jz.f3
mov     word[coins], 99
.f3 : push    word KEY_F3
call    ConsumeKey
or ax, ax
jz.f4
cmp     word[mario_hp], 2
jae.f4
mov     word[mario_hp], 2
mov     word[mario_form], 1
sub     word[mario_y], 16
mov     word[mario_h], 32
.f4:    push    word KEY_F4
call    ConsumeKey
or ax, ax
jz.out
mov     word[mario_x], 784
mov     word[camera_x], 624
.out:   PROC_LEAVE 0
; StartWin - flag pole touched : score by height, freeze clock, snap to pole
StartWin :
PROC_ENTER
mov     bx, [mario_y]
add     bx, [mario_h]
dec     bx
shr     bx, 4; map row of Mario's feet
cmp     bx, 11
jbe.row_ok
mov     bx, 11
.row_ok:
shl     bx, 1
push    word[flag_points + bx]
call    AddScore
mov     ax, [pole_col]
shl     ax, 4
sub     ax, 7
mov[mario_x], ax
mov     word[mario_xl], 0
mov     word[mario_vx], 0
mov     word[mario_vy], 0
mov     word[mario_ground], 0; hanging pose
mov     word[mario_facing], 1
mov     word[win_phase], 0
mov     word[win_timer], 0
mov     byte[state], ST_WINSEQ
PROC_LEAVE 0

; ----------------------------------------------------------------PAUSED
StatePaused :
PROC_ENTER
push    word KEY_P
call    ConsumeKey
or ax, ax
jz.esc
mov     byte[state], ST_PLAYING
jmp.out
.esc:   push    word KEY_ESC
call    ConsumeKey
or ax, ax
jz.out
mov     byte[state], ST_TITLE
call    FlushKeys
.out:   PROC_LEAVE 0

; ----------------------------------------------------------------DYING
StateDying :
PROC_ENTER
inc     word[death_timer]
mov     ax, [mario_vy]
add     ax, GRAVITY
cmp     ax, MAX_FALL
jle.g
mov     ax, MAX_FALL
.g:     mov[mario_vy], ax
push    word mario_yl
push    ax
call    AddFixed; no collisions while dying
push    word[camera_x]
call    RenderGame
call    Present
mov     ax, [death_timer]
cmp     ax, 150
jae.finish
cmp     ax, 45; about 1.5 seconds
jb.out
cmp     word[mario_y], 200
jl.out
.finish:
dec     word[lives]
mov     word[state_timer], LIFELOST_FRAMES
mov     byte[state], ST_LIFELOST
cmp     word[lives], 0
jg.out
mov     byte[state], ST_GAMEOVER
call    FlushKeys
.out:   PROC_LEAVE 0

; ------------------------------------------------------------ - LIFE LOST
StateLifeLost :
PROC_ENTER
RECT    0, 0, SCREEN_W, SCREEN_H, COL_BLACK
TEXT    124, 72, str_world_full, COL_WHITE
SPRITE  124, 100, spr_small_stand, 0
TEXT    148, 106, str_x, COL_WHITE
NUM     164, 106, [lives], 0, 2, COL_WHITE
call    Present
dec     word[state_timer]
jnz.out
call    ResetLevel
mov     byte[state], ST_PLAYING
.out:   PROC_LEAVE 0

; --------------------------------------------------------------WIN SEQUENCE
StateWinSeq :
PROC_ENTER
cmp     word[win_phase], 0
jne.walk
mov     ax, [mario_y]; slide down the pole, 3 px per frame
add     ax, 3
mov     bx, ax
add     bx, [mario_h]
cmp     bx, 144; top of the base block
jl.slide_ok
mov     ax, 144
sub     ax, [mario_h]
mov     word[win_phase], 1
mov     word[mario_ground], 1
mov     word[mario_vx], WALK_MAX
mov     word[win_timer], 0
.slide_ok:
mov[mario_y], ax
jmp     short.draw
.walk : inc     word[mario_x]; walk towards the castle for 1 second
inc     word[mario_anim]
inc     word[win_timer]
cmp     word[win_timer], 30
jb.draw
mov     ax, [time_left]; time bonus : seconds left x 50
mov     dx, 50
mul     dx
mov[bonus_points], ax
push    ax
call    AddScore
mov     byte[state], ST_LEVELDONE
call    FlushKeys
jmp.out
.draw:  push    word[camera_x]
call    RenderGame
call    Present
.out : PROC_LEAVE 0

; ------------------------------------------------------ - LEVEL COMPLETE
StateLevelDone :
PROC_ENTER
push    word KEY_ENTER
call    ConsumeKey
or ax, ax
jz.draw
mov     byte[state], ST_TITLE
call    FlushKeys
jmp.out
.draw:  RECT    0, 0, SCREEN_W, SCREEN_H, COL_BLACK
TEXTBIG 48, 28, str_complete, COL_YELLOW, 2
TEXT    64, 72, str_score, COL_WHITE
NUM     168, 72, [score_lo], [score_hi], 6, COL_WHITE
TEXT    64, 88, str_coins, COL_WHITE
NUM     168, 88, [coins], 0, 2, COL_WHITE
TEXT    64, 104, str_timeleft, COL_WHITE
mov     ax, [bonus_points]
xor dx, dx
mov     bx, 50
div     bx; seconds left = bonus / 50
NUM     168, 104, ax, 0, 3, COL_WHITE
TEXT    200, 104, str_times50, COL_WHITE
TEXT    64, 120, str_bonus, COL_WHITE
NUM     168, 120, [bonus_points], 0, 5, COL_YELLOW
TEXT    80, 160, str_enter, COL_WHITE
call    Present
.out:   PROC_LEAVE 0

; --------------------------------------------------------------GAME OVER
StateGameOver :
PROC_ENTER
push    word KEY_ENTER
call    ConsumeKey
or ax, ax
jz.draw
mov     byte[state], ST_TITLE
call    FlushKeys
jmp.out
.draw:  RECT    0, 0, SCREEN_W, SCREEN_H, COL_BLACK
TEXTBIG 72, 56, str_gameover, COL_RED, 2
TEXT    80, 104, str_final, COL_WHITE
NUM     184, 104, [score_lo], [score_hi], 6, COL_WHITE
TEXT    80, 150, str_enter, COL_WHITE
call    Present
.out:   PROC_LEAVE 0

; ============================================================================ =
;  DATA
; ============================================================================ =
state_table     dw      StateTitle, StatePlaying, StatePaused, StateDying
dw      StateLifeLost, StateWinSeq, StateLevelDone
dw      StateGameOver, 0

stomp_table     dw      100, 200, 400, 500, 800, 1000, 2000, 4000, 5000, 8000
flag_points     dw      5000, 5000, 5000, 5000, 2000, 800, 400, 400, 100, 100, 100, 100

small_sprites   dw      spr_small_stand, spr_small_run1, spr_small_run2, spr_small_jump
super_sprites   dw      spr_super_stand, spr_super_run, spr_super_run, spr_super_jump

; palette: 16 colours, 6 - bit R, G, B
palette         db      0, 0, 0, 23, 37, 63, 54, 10, 0, 63, 47, 44
db      34, 5, 0, 50, 19, 3, 0, 0, 0, 63, 63, 63
db      62, 46, 0, 0, 42, 0, 0, 22, 0, 63, 38, 14
db      0, 16, 50, 47, 47, 47, 29, 29, 29, 40, 60, 16

; background colours, 6 - bit R, G, B for palette indices 16..31
bg_palette      db      14, 26, 58, 18, 31, 60, 23, 37, 63, 30, 44, 63
db      38, 51, 63, 46, 57, 63, 34, 52, 50, 26, 44, 44
db      24, 52, 20, 14, 40, 16, 63, 63, 63, 50, 55, 63
db      63, 60, 28, 60, 60, 46, 0, 0, 0, 0, 0, 0

; hill height ramp(smooth step 0..31)
hill_curve:
db      0, 0, 0, 0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 4, 4
db      5, 5, 6, 6, 7, 8, 8, 9, 10, 11, 11, 12, 13, 14, 14, 15
db      16, 17, 17, 18, 19, 20, 20, 21, 22, 23, 23, 24, 25, 25, 26, 26
db      27, 27, 28, 28, 29, 29, 29, 30, 30, 30, 31, 31, 31, 31, 31, 31

; cloud picture : column offset, row offset, width, colour(0FFh ends the list)
cloud_shape     db      24, 0, 14, BG_CLOUD
db      20, 1, 22, BG_CLOUD
db      8, 2, 12, BG_CLOUD
db      16, 2, 30, BG_CLOUD
db      4, 3, 44, BG_CLOUD
db      2, 4, 50, BG_CLOUD
db      0, 5, 52, BG_CLOUD
db      0, 6, 52, BG_CLOUD
db      2, 7, 48, BG_CLOUD2
db      6, 8, 40, BG_CLOUD2
db      0FFh
; cloud positions(base x, y); the pattern repeats every 512 pixels
cloud_tab       dw      20, 40, 120, 64, 230, 32, 330, 76, 430, 52

; ASCII art character->palette index(pairs, zero terminated)
colour_pairs    db      's', 1, 'R', 2, 'k', 3, 'B', 4, 'O', 5, 'K', 6, 'W', 7, 'Y', 8
db      'G', 9, 'D', 10, 'T', 11, 'U', 12, 'L', 13, 'X', 14, 'H', 15, 0
; level map character->tile code
tile_pairs      db      'G', 1, 'B', 2, 'Q', 3, 'M', 4, 'E', 5, '<', 6, '>', 7, '(', 8
db      ')', 9, 'S', 10, 'C', 11, '|', 12, 'o', 13, 'F', 14, 0

str_title1      db      'SUPER MARIO', 0
str_title2      db      'ENGINE', 0
str_start       db      'START GAME', 0
str_exit        db      'EXIT', 0
str_arrow       db      '>', 0
str_course      db      'EL2003 COAL  FALL 2026', 0
str_team        db      'TEAM: STUDENT 1 + STUDENT 2', 0
str_score       db      'SCORE', 0
str_coins       db      'COINS', 0
str_world       db      'WORLD', 0
str_world_val   db      '1-1', 0
str_world_full  db      'WORLD 1-1', 0
str_time        db      'TIME', 0
str_lives       db      'LIVES', 0
str_x           db      'x', 0
str_paused      db      'PAUSED', 0
str_complete    db      'LEVEL COMPLETE', 0
str_timeleft    db      'TIME LEFT', 0
str_times50     db      'x 50', 0
str_bonus       db      'TIME BONUS', 0
str_enter       db      'PRESS ENTER', 0
str_gameover    db      'GAME OVER', 0
str_final       db      'FINAL SCORE', 0
str_coltest     db      'COLOUR TEST', 0
msg_no_memory   db      'Not enough memory.', 13, 10, '$'

; ----system variables
fb_seg          dw      0
bg_seg          dw      0
bg_key1         dw      0FFFFh; last painted hill / cloud position
bg_key2         dw      0FFFFh
font_seg        dw      0
font_off        dw      0
old_kbd         dd      0
old_timer       dd      0
tick_counter    dw      0
tick_acc        dw      0
last_tick       dw      0
tick_delta      dw      1
kb_ext          db      0
frame_cnt       dw      0
glyph_buf       times 8 db 0
; ----game variables
state           db      ST_TITLE
title_sel       db      0
score_lo        dw      0; 32 - bit score : low word first
score_hi        dw      0
coins           dw      0
lives           dw      START_LIVES
time_left       dw      LEVEL_TIME
clock_acc       dw      0
camera_x        dw      0
state_timer     dw      0
death_timer     dw      0
win_phase       dw      0
win_timer       dw      0
bonus_points    dw      0
pole_hit        dw      0
pole_col        dw      0
pop_x           dw      0
pop_y           dw      0
pop_timer       dw      0
; ----hero data
mario_xl        dw      0
mario_x         dw      32
mario_yl        dw      0
mario_y         dw      144
mario_vx        dw      0
mario_vy        dw      0
mario_h         dw      16
mario_hp        dw      1
mario_form      dw      0
mario_ground    dw      1
mario_facing    dw      1
mario_invuln    dw      0
mario_chain     dw      0
mario_anim      dw      0
mario_dead      dw      0
mario_prev_feet dw      160

enemy_init:     ENEMY   ET_GOOMBA, 15, 9
ENEMY   ET_GOOMBA, 24, 9
ENEMY   ET_GOOMBA, 26, 9
ENEMY   ET_GOOMBA, 36, 9
ENEMY   ET_KOOPA, 40, 9
ENEMY   ET_GOOMBA, 43, 9
ENEMY   ET_KOOPA, 48, 9
ENEMY   ET_NONE, 0, 0

; ----level: original(never changed) and working copy
level_original :
db      "............................................................"; row  0
db      "........................................................o..."; row  1
db      "........................................................F..."; row  2
db      "........................................................|..."; row  3
db      "........................................................|..."; row  4
db      ".........CC.............................................|..."; row  5
db      "........Q..BMBQB......Q.BBBB........BBMBB............S..|..."; row  6
db      ".............................CCC.<>..........CC.....SSCC|..."; row  7
db      ".....CCC...........<>............()................SSS..|..."; row  8
db      "...................()............()...............SSSS..S..."; row  9
db      "GGGGGGGGGGGGGGGGGGGGGGGGGGGGG...GGGGGGGGGGGGG..GGGGGGGGGGGGG"; row 10
db      "GGGGGGGGGGGGGGGGGGGGGGGGGGGGG...GGGGGGGGGGGGG..GGGGGGGGGGGGG"; row 11

; ----art: 16x16 bitmaps written as text, translated at start - up
% macro ROW 1
% strlen _n % 1
% if _n != 16
% error "art row is not 16 characters"
% endif
db % 1
% endmacro

% macro SKYROW 0
ROW     "ssssssssssssssss"
% endmacro
% macro BLANK 0
ROW     "................"
% endmacro

art_start :
; ------------------------------------------------------------ - tiles 0..14
tile_gfx:
; 0 sky
% rep 16
SKYROW
% endrep
; 1 ground
ROW     "KKKKKKKKKKKKKKKK"
% rep 6
ROW     "BBBBBBBKBBBBBBBK"
% endrep
ROW     "KKKKKKKKKKKKKKKK"
% rep 7
ROW     "KBBBBBBBKBBBBBBB"
% endrep
ROW     "KKKKKKKKKKKKKKKK"
; 2 brick
ROW     "KKKKKKKKKKKKKKKK"
% rep 6
ROW     "OOOOOOOKOOOOOOOK"
% endrep
ROW     "KKKKKKKKKKKKKKKK"
% rep 7
ROW     "KOOOOOOOKOOOOOOO"
% endrep
ROW     "KKKKKKKKKKKKKKKK"
; 3 and 4: "?" block(coin / mushroom look the same)
% rep 2
ROW     "KKKKKKKKKKKKKKKK"
ROW     "KYYYYYYYYYYYYYYK"
ROW     "KYYYYYBBBBYYYYYK"
ROW     "KYYYYBBYYBBYYYYK"
ROW     "KYYYYBBYYBBYYYYK"
ROW     "KYYYYYYYBBYYYYYK"
ROW     "KYYYYYYBBYYYYYYK"
ROW     "KYYYYYYBBYYYYYYK"
ROW     "KYYYYYYBBYYYYYYK"
ROW     "KYYYYYYYYYYYYYYK"
ROW     "KYYYYYYBBYYYYYYK"
ROW     "KYYYYYYBBYYYYYYK"
ROW     "KYYYYYYYYYYYYYYK"
ROW     "KYYYYYYYYYYYYYYK"
ROW     "KYYYYYYYYYYYYYYK"
ROW     "KKKKKKKKKKKKKKKK"
% endrep
; 5 empty block
ROW     "KKKKKKKKKKKKKKKK"
% rep 14
ROW     "KBBBBBBBBBBBBBBK"
% endrep
ROW     "KKKKKKKKKKKKKKKK"
; 6 pipe top - left
ROW     "KKKKKKKKKKKKKKKK"
% rep 14
ROW     "KGHHGGGGGGGGGGGG"
% endrep
ROW     "KKKKKKKKKKKKKKKK"
; 7 pipe top - right
ROW     "KKKKKKKKKKKKKKKK"
% rep 14
ROW     "GGGGGGGGGGGGDDGK"
% endrep
ROW     "KKKKKKKKKKKKKKKK"
; 8 pipe body - left
% rep 16
ROW     "sKGHHGGGGGGGGGGG"
% endrep
; 9 pipe body - right
% rep 16
ROW     "GGGGGGGGGGGDDGKs"
% endrep
; 10 stair block
ROW     "KKKKKKKKKKKKKKKK"
ROW     "KTTTTTTTTTTTTTBK"
% rep 12
ROW     "KTOOOOOOOOOOOOBK"
% endrep
ROW     "KBBBBBBBBBBBBBBK"
ROW     "KKKKKKKKKKKKKKKK"
; 11 coin
SKYROW
SKYROW
ROW     "ssssssYYYYssssss"
ROW     "sssssYYWYYYsssss"
ROW     "sssssYYWYYYsssss"
ROW     "sssssYYWYYBsssss"
ROW     "sssssYYWYYBsssss"
ROW     "sssssYYWYYBsssss"
ROW     "sssssYYWYYBsssss"
ROW     "sssssYYWYYBsssss"
ROW     "sssssYYWYYBsssss"
ROW     "sssssYYYYBBsssss"
ROW     "ssssssYYBBssssss"
SKYROW
SKYROW
SKYROW
; 12 flag pole
% rep 16
ROW     "sssssssGDsssssss"
% endrep
; 13 pole top ball
% rep 5
SKYROW
% endrep
ROW     "ssssssGGGGssssss"
ROW     "sssssGHHGGDsssss"
ROW     "sssssGHGGGDsssss"
ROW     "sssssGGGGGDsssss"
ROW     "ssssssGDDDssssss"
ROW     "sssssssGDsssssss"
% rep 5
ROW     "sssssssGDsssssss"
% endrep
; 14 pole with flag cloth
ROW     "sssssssGDsssssss"
ROW     "sssssssGDsssssss"
ROW     "WWWWWWWGDsssssss"
ROW     "sWWWWWWGDsssssss"
ROW     "ssWWWWWGDsssssss"
ROW     "sssWWWWGDsssssss"
ROW     "ssssWWWGDsssssss"
ROW     "sssssWWGDsssssss"
% rep 8
ROW     "sssssssGDsssssss"
% endrep

; ----------------------------------------------------------Small Mario
spr_small_stand :
ROW     "....RRRRR......."
ROW     "...RRRRRRRRR...."
ROW     "...BBBkkkKk....."
ROW     "..BkBkkkkKkkk..."
ROW     "..BkBBkkkkKkkk.."
ROW     "..BBkkkkKKKK...."
ROW     "....kkkkkkk....."
ROW     "...RRURRRR......"
ROW     "..RRRURRURRR...."
ROW     ".RRRRUUUURRRR..."
ROW     ".kkRUYUUYURkk..."
ROW     ".kkkUUUUUUkkk..."
ROW     ".kkUUUUUUUUkk..."
ROW     "...UUU..UUU....."
ROW     "..BBB....BBB...."
ROW     ".BBBB....BBBB..."
spr_small_run1:
ROW     "....RRRRR......."
ROW     "...RRRRRRRRR...."
ROW     "...BBBkkkKk....."
ROW     "..BkBkkkkKkkk..."
ROW     "..BkBBkkkkKkkk.."
ROW     "..BBkkkkKKKK...."
ROW     "....kkkkkkk....."
ROW     "...RRURRRR......"
ROW     "..RRRURRURRR...."
ROW     ".RRRRUUUURRRR..."
ROW     ".kkRUYUUYURkk..."
ROW     "..kUUUUUUUUkk..."
ROW     "..kUUUUUUUU.k..."
ROW     ".BBBUUU..UUU...."
ROW     ".BBB.....UUBB..."
ROW     "..B........BBB.."
spr_small_run2:
ROW     "....RRRRR......."
ROW     "...RRRRRRRRR...."
ROW     "...BBBkkkKk....."
ROW     "..BkBkkkkKkkk..."
ROW     "..BkBBkkkkKkkk.."
ROW     "..BBkkkkKKKK...."
ROW     "....kkkkkkk....."
ROW     "...RRURRRR......"
ROW     "..RRRURRURRR...."
ROW     ".RRRRUUUURRRR..."
ROW     "..kRUYUUYURkk..."
ROW     "...kUUUUUUUk...."
ROW     "....UUUUUUU....."
ROW     "....UUU.UUUBB..."
ROW     "...BBB....BBB..."
ROW     "...BBB....BBB..."
spr_small_jump:
ROW     "....RRRRR...kk.."
ROW     "...RRRRRRRRRkk.."
ROW     "...BBBkkkKkkk..."
ROW     "..BkBkkkkKkkk..."
ROW     "..BkBBkkkkKkkk.."
ROW     "..BBkkkkKKKK...."
ROW     "....kkkkkkk.R..."
ROW     "..RRRURRRURRR..."
ROW     ".RRRRRURRURRRR.."
ROW     ".RRRRUUUUURRRR.."
ROW     "kkRRUYUUUYURR..."
ROW     "kkkUUUUUUUUU...."
ROW     "..kUUUUUUUUUBB.."
ROW     "...UUUU..UUBBB.."
ROW     "..BBB.....BBBB.."
ROW     ".BBBB..........."
; ---------------------------------------------------------- - Super Mario
% macro SUPER_TOP 0
ROW     "....RRRRR......."
ROW     "...RRRRRRRRR...."
ROW     "...BBBkkkKk....."
ROW     "..BkBkkkkKkkk..."
ROW     "..BkBBkkkkKkkk.."
ROW     "..BBkkkkKKKK...."
ROW     "....kkkkkkk....."
ROW     "...RRRURRRR....."
ROW     "..RRRRURRURRRR.."
ROW     ".RRRRRUUUURRRRR."
ROW     ".kkRRUYUUYURRkk."
ROW     ".kkkRUUUUUURkkk."
ROW     ".kkkUUUUUUUUkkk."
ROW     "..kkUUUUUUUUkk.."
ROW     "...UUUUUUUUUU..."
ROW     "..UUUUUUUUUUUU.."
% endmacro
spr_super_stand :
SUPER_TOP
ROW     "..UUUUUUUUUUUU.."
ROW     "..UUUUUUUUUUUU.."
ROW     "..UUUUUUUUUUUU.."
% rep 8
ROW     "..UUUUU..UUUUU.."
% endrep
ROW     "..UUUUU..UUUUU.."
ROW     "..BBBBB..BBBBB.."
ROW     ".BBBBBB..BBBBBB."
ROW     ".BBBBBB..BBBBBB."
spr_super_run:
SUPER_TOP
ROW     "..UUUUUUUUUUUU.."
ROW     "..UUUUUUUUUUUU.."
ROW     "..UUUUUUUUUUUU.."
ROW     ".UUUUU...UUUUU.."
ROW     ".UUUUU....UUUU.."
ROW     "UUUUU.....UUUU.."
ROW     "UUUU......UUUU.."
ROW     "UUUU.......UUU.."
ROW     "BBBB.......UUU.."
ROW     "BBBBB......UUU.."
ROW     "BBBBB......BBBB."
ROW     ".BBB.......BBBB."
ROW     "...............B"
ROW     "................"
ROW     "................"
ROW     "................"
spr_super_jump:
SUPER_TOP
ROW     "..UUUUUUUUUUUU.."
ROW     "..UUUUUUUUUUUU.."
ROW     "..UUUUUUUUUUUU.."
ROW     "..UUUUU..UUUUUU."
ROW     "..UUUUU...UUUUU."
ROW     "..UUUU.....UUUU."
ROW     "..UUUU.....UUUU."
ROW     ".BBBBB.....UUUU."
ROW     ".BBBBB.....BBBBB"
ROW     ".BBBB......BBBBB"
ROW     "................"
ROW     "................"
ROW     "................"
ROW     "................"
ROW     "................"
ROW     "................"

; ------------------------------------------------------------ - enemies etc.
spr_goomba:
BLANK
ROW     ".....BBBBBB....."
ROW     "...BBBBBBBBBB..."
ROW     "..BBBBBBBBBBBB.."
ROW     ".BBBBBBBBBBBBBB."
ROW     ".BBKKBBBBBBKKBB."
ROW     "BBBKWWBBBBWWKBBB"
ROW     "BBBBKWKBBKWKBBBB"
ROW     "BBBBBBBBBBBBBBBB"
ROW     "..BBBBTTTTBBBB.."
ROW     "....TTTTTTTT...."
ROW     "....TTWWWWTT...."
ROW     "....TTTTTTTT...."
ROW     "...KKK....KKK..."
ROW     "..KKKKK..KKKKK.."
ROW     "..KKKKK..KKKKK.."
spr_goomba_flat:
% rep 11
BLANK
% endrep
ROW     "...BBBBBBBBBB..."
ROW     ".BBBKWBBBBWKBBB."
ROW     "BBBBBBBBBBBBBBBB"
ROW     ".TTTTTTTTTTTTTT."
ROW     "..KKKK....KKKK.."
spr_koopa:
ROW     "......kkkk......"
ROW     ".....kkkkkk....."
ROW     ".....kKWkkkk...."
ROW     ".....kkkkkk....."
ROW     "......kkkk......"
ROW     "....GGGGGGGG...."
ROW     "...GGDGGGGDGG..."
ROW     "..GGGDGGGGDGGG.."
ROW     "..GGDDGGGGDDGG.."
ROW     "..GGGGGGGGGGGG.."
ROW     "..GGGDGGGGDGGG.."
ROW     "..TTGGGGGGGGTT.."
ROW     "...TTTTTTTTTT..."
ROW     "...kk......kk..."
ROW     "..kkkk....kkkk.."
ROW     "..BBBB....BBBB.."
spr_shell:
BLANK
BLANK
BLANK
BLANK
ROW     ".....GGGGGG....."
ROW     "...GGGGGGGGGG..."
ROW     "..GGDGGGGGGDGG.."
ROW     ".GGGDGGWWGGDGGG."
ROW     ".GGDDGWWWWGDDGG."
ROW     ".GGGGGGWWGGGGGG."
ROW     ".GGDGGGGGGGGDGG."
ROW     ".TGGDDGGGGDDGGT."
ROW     ".TTTGGGGGGGGTTT."
ROW     "..TTTTTTTTTTTT.."
ROW     "...TTTTTTTTTT..."
BLANK
spr_mushroom :
BLANK
ROW     ".....RRRRRR....."
ROW     "...RRRWWWWRRR..."
ROW     "..RRWWWWWWRRRR.."
ROW     ".RRRWWWWWWRRWWR."
ROW     ".RRRRWWWWRRRWWR."
ROW     "RRWWRRRRRRRWWRRR"
ROW     "RWWWWRRRRRRWWWRR"
ROW     "RWWWWRRRRRRRRRRR"
ROW     "RRWWRRRRRRRRWWRR"
ROW     "..KKTTTTTTTTKK.."
ROW     "....TTKTTKTT...."
ROW     "....TTTTTTTT...."
ROW     "....TTTTTTTT...."
ROW     ".....TTTTTT....."
BLANK
spr_coin :
BLANK
BLANK
ROW     "......YYYY......"
ROW     ".....YYWYYY....."
ROW     ".....YYWYYB....."
ROW     ".....YYWYYB....."
ROW     ".....YYWYYB....."
ROW     ".....YYWYYB....."
ROW     ".....YYWYYB....."
ROW     ".....YYWYYB....."
ROW     ".....YYYYBB....."
ROW     "......YYBB......"
BLANK
BLANK
BLANK
BLANK
spr_heart_full :
BLANK
BLANK
ROW     "..RRRR....RRRR.."
ROW     ".RRWRRR..RRRRR.."
ROW     ".RWRRRRRRRRRRR.."
ROW     ".RRRRRRRRRRRRR.."
ROW     ".RRRRRRRRRRRRR.."
ROW     "..RRRRRRRRRRR..."
ROW     "...RRRRRRRRR...."
ROW     "....RRRRRRR....."
ROW     ".....RRRRR......"
ROW     "......RRR......."
ROW     ".......R........"
BLANK
BLANK
BLANK
spr_heart_empty :
BLANK
BLANK
ROW     "..XXXX....XXXX.."
ROW     ".X....X..X....X."
ROW     ".X.....XX.....X."
ROW     ".X............X."
ROW     ".X............X."
ROW     "..X..........X.."
ROW     "...X........X..."
ROW     "....X......X...."
ROW     ".....X....X....."
ROW     "......X..X......"
ROW     ".......XX......."
BLANK
BLANK
BLANK
art_end :

; ----big tables(zero filled)
key_state       times 128 db 0
key_hit         times 128 db 0
xlat_tab        times 256 db 0
work_map        times MAP_W * MAP_H db 0
enemies         times ENT_COUNT * E_SIZE db 0
