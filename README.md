# Surviving Mars: macOS 27 launch-crash fix (Steam, Mac version)

Since macOS 27, the Mac version of **Surviving Mars** (Steam) usually crashes as soon as it launches.
It sometimes starts, but most launches fail. The crash report says:

```
Exception Type:    EXC_BAD_INSTRUCTION (SIGILL)
Application Specific Information:
Invalid view geometry: height is NaN
...
-[NSWindow initWithContentRect:styleMask:backing:defer:]
-[AppDelegate applicationDidFinishLaunching:] + 99
```

This repository has a small, auditable script that fixes the crash by changing **4 bytes** in the game's
executable. It only touches the one exact file it was written for, it makes a verified backup, and it can undo itself.

## Quick start

1. Quit Surviving Mars.
2. Download `patch.sh` and read it. It's about 150 lines of plain bash.
3. In Terminal:

   ```bash
   bash patch.sh --check   # tells you whether your copy is the supported build; changes nothing
   bash patch.sh           # applies the fix
   ```

4. Launch the game from Steam as usual.

If your Steam library isn't in the default location, pass the path to the app:

```bash
bash patch.sh "/Volumes/Games/SteamLibrary/steamapps/common/Surviving Mars/MarsSteam.app"
```

To undo: `bash patch.sh --restore`. You can also use Steam's **Verify integrity of game files**.

> **Note:** a Steam update, or "Verify integrity of game files", puts the original binary back. If the crash returns, run the script again.

## What's actually wrong

When the game starts, it creates its main window with a hard-coded **size** of 1024×768 and is meant to place it at
some **origin** (x, y). The compiled code never writes that origin. It reads the two values from a stack slot that was
never set, so the window position is whatever leftover data happens to be in memory:

```asm
-[AppDelegate applicationDidFinishLaunching:]
  +45  movaps 0x1cfb4c(%rip), %xmm0   ; size = {1024.0, 768.0}   (constant, fine)
  +52  movups %xmm0, -0x38(%rbp)
  +63  movups -0x48(%rbp), %xmm0      ; origin = ??? <- this slot is never written
  +67  movups -0x38(%rbp), %xmm1
  +71  movups %xmm1, 0x10(%rsp)       ; pass NSRect {origin, size} on the stack
  +76  movups %xmm0, (%rsp)
  ...
  +96  call   objc_msgSend            ; -[HGWindow initWithContentRect:styleMask:backing:defer:]
```

Older versions of macOS tolerated garbage window coordinates. macOS 27's AppKit validates view geometry, and
when the garbage origin makes the frame height come out as NaN, AppKit stops the process on purpose with
`SIGILL`. The leftover data changes from launch to launch, which is why the game **occasionally** starts
(for example right after a reboot) and usually doesn't.

This is a bug in the game. It isn't caused by Rosetta, the Steam overlay, your display setup or a corrupt install, so
those workarounds don't help.

## What the patch changes

One instruction, at file offset `0x5dee2f` (virtual address `0x1005dee2f`):

| | Bytes | Instruction | Effect |
|---|---|---|---|
| Before | `0f 10 45 b8` | `movups -0x48(%rbp),%xmm0` | origin = uninitialised memory |
| After  | `0f 57 c0 90` | `xorps %xmm0,%xmm0` + `nop` | origin = (0, 0) |

The replacement is exactly the same length, so nothing else in the file moves. The window is created at (0, 0) with
size 1024×768, and the game then resizes and positions it using your video settings as normal.

## Safety checks the script performs

- **Exact-file match:** it computes the SHA-256 of `MarsSteam` and only continues if it equals the known Steam build
  (`CFBundleVersion 05-09-2022_14:44:56`, 11,162,416 bytes). Any other file is reported and left alone.
- **Byte check:** it confirms the 4 bytes at the offset are the expected original bytes.
- **Verified backup:** it copies the original to `MarsSteam.original-736c5ccd8d65` next to the binary and verifies the
  copy's SHA-256. An existing backup is never overwritten unless it's a verified original.
- **Patch a copy first:** it patches a temporary copy, checks that its SHA-256 equals the expected patched hash and that
  the only changed bytes are inside that one 4-byte instruction (3 bytes change; the first, `0f`, is the same), then
  moves it into place. If anything fails, the original is left untouched.
- **Idempotent:** running it on an already-patched file does nothing.
- **Running-game check:** it won't modify the file while the game is running.
- **No downloads, no `sudo`, no other files touched.** It uses only tools that ship with macOS (`shasum`, `xxd`,
  `dd`, `cmp`).

| File | SHA-256 |
|---|---|
| Original (Steam) | `736c5ccd8d651f280841108389a4770dcf6cd6c8624236336f3f00d9b04bba24` |
| Patched | `1e37cfebf9818ea57aa5fed78b95a27c081e4e006fe24aca8ad47767fd2802c2` |

You can check your own file before and after:

```bash
shasum -a 256 "$HOME/Library/Application Support/Steam/steamapps/common/Surviving Mars/MarsSteam.app/Contents/MacOS/MarsSteam"
```

## Verify it yourself

You don't have to trust the script. With Xcode command-line tools installed, you can see the instruction before and
after:

```bash
BIN="$HOME/Library/Application Support/Steam/steamapps/common/Surviving Mars/MarsSteam.app/Contents/MacOS/MarsSteam"
xxd -s 0x5dee2f -l 4 "$BIN"
lldb -b -o "disassemble -n '-[AppDelegate applicationDidFinishLaunching:]'" "$BIN" | sed -n '1,30p'
```

## "Unknown build"?

If the script reports **UNKNOWN BUILD**, your `MarsSteam` isn't the file this patch was made for. It might be a different
Steam branch, a GOG copy, or a modified file. The same bug probably exists at a different offset, but this script
deliberately won't guess. Please open an issue and include the SHA-256 the script printed.

## Notes

- The executable isn't code-signed by the developer, so changing it doesn't break a signature. It runs under Rosetta
  2 exactly as before.
- Tested on macOS 27.0.1, Apple Silicon (M5 Max).
- Not affiliated with Haemimont Games or Paradox Interactive. Use at your own risk. The backup and `--restore` are
  there so you can always get back to the original.

## License

MIT. See [LICENSE](LICENSE).
