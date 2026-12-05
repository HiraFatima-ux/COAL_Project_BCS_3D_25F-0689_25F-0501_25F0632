# COAL_Project_BCS_3D_25F-0689_25F-0501_25F0632
Super Mario Engine: a 16-bit side-scrolling platform game in x86 Assembly (NASM, DOSBox, VGA Mode 13h). EL2003 COAL Semester Project, Fall 2026.
# Super Mario Engine

A 16-bit side-scrolling platform game in x86 Real Mode Assembly (NASM, DOSBox, VGA Mode 13h).
EL2003 Computer Organization and Assembly Language, Semester Project, Fall 2026.

## Team (BCS-3D)

| Name | Roll Number | Modules |
|---|---|---|
| Hira Fatima | 25F-0689 | 1–5: skeleton, video, level map, sprites, frame buffer |
| Maryam Majeed | 25F-0501 | 6–10: camera, keyboard, timer, physics, collision |
| Noor ul Hudda | 25F-0632 | 11–15: enemies, blocks, HUD, game states, win/lose/exit |

## Build and Run

Requires NASM and DOSBox 0.74-3 or later.

```
nasm -f bin mario.asm -o MARIO.COM
```

In DOSBox (replace the path with your project folder):

```
mount c C:\path\to\project
c:
MARIO.COM
```

Set `cycles=max` in the DOSBox configuration.

## Controls

| Key | Action |
|---|---|
| Left / Right | Move |
| Left Shift | Run |
| Space | Jump (hold to jump higher) |
| Up / Down | Move menu highlight |
| Enter | Select / continue |
| P | Pause / resume |
| Esc | Back to title; exit from the title |

## Debug Keys

| Key | Effect |
|---|---|
| F1 (title screen, held) | Colour test screen |
| F1 (playing) | Set time to 5 seconds |
| F2 | Set coins to 99 |
| F3 | Become Super Mario |
| F4 | Jump close to the flag |

## Memory Layout

- The program is a single `.COM` file: code, data and stack share one 64 KB segment.
- At start-up it shrinks its memory block to 64 KB (`INT 21h, AH=4Ah`) and allocates a second 64,000-byte segment for the frame buffer (`AH=48h`).
- Each frame is drawn into the buffer and copied to `A000h` with `REP MOVSW`.
- The level has an original copy and a working copy; a reset restores it with `REP MOVSB`.

## Game States

A state variable indexes a jump table.

| State | Behaviour |
|---|---|
| Title | Choose START or EXIT |
| Playing | Main game; P pauses, Esc returns to the title |
| Paused | Game and clock frozen |
| Dying | Death animation, then one life is removed |
| Life Lost | Shows remaining lives, then restarts the level |
| Win Sequence | Mario slides down the pole and walks on |
| Level Complete | Time bonus (seconds × 50); Enter returns to the title |
| Game Over | Final score; Enter returns to the title |
| Exit | Restores keyboard, timer and text mode, then returns to DOS |

## Bonus Features

- Walking animation
- "Hurry" blink when time is below 100

## Deviations from the Manual

- The flag pole's top is in map row 1, making it one tile taller than specified.
- There is no separate `ResetMap` procedure; `ResetLevel` restores the map.

## Known Limitations

- Only one level.
- No sound.
- High score is not saved.
- Super Mario has only one running frame.
