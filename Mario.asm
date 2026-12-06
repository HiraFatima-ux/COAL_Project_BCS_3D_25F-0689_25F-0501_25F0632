; =============================================================================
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
        pop     es
        PROC_LEAVE 0
