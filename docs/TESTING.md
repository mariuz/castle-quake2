# Testing

The port is checked by machine on every push: unit tests, scripted play sessions under a virtual display, and screenshot comparisons ([`.github/workflows/build.yml`](../.github/workflows/build.yml)). You can use the same tools to reproduce a bug, check a change, or turn a playthrough into a test.

## Unit tests

`tests/` is a separate console project (it uses the game's units from `../code/`). It runs about 410 checks against the bundled demo PAK. They cover:
- the file formats: PAK, PCX, WAL, BSP and QBSP, MD2, SP2;
- the map queries: contents, PVS, PHS, areas, light, traces;
- the game tables: monster attacks and moves, gun timing, gibs, settings, gamepad mapping;
- the level compiler and the random level generator;
- mod loading.

```powershell
cd tests
castle-engine compile
.\castle-quake2-tests.exe     # run from tests/: it loads ../data/paks/quake2_demo.pak
.\castle-quake2-tests.exe --retail <path>\baseq2\pak0.pak   # the full game's monster tables against its models (not in CI)
.\castle-quake2-tests.exe --retail auto     # the same with an installed Quake II's pak0.pak (GOG / Steam, remaster first; or gog / steam)
```

Testing the game on retail data: `-basedir auto` (or `gog` / `steam`) finds an installed Quake II (see [MODDING.md](MODDING.md)); autotests never pick one up without it, so CI results don't depend on what is installed:

```powershell
.\castle-quake2.exe -basedir auto --map-report retail.md
.\castle-quake2.exe -basedir auto --autotest base1 test_output\base1 --demo "W:2,S,K,C:4,W:1,N:0,W:1.5,X,W:0.5,S,V,Q"
.\castle-quake2.exe -basedir auto -game rogue --autotest rmine1 test_output\rmine1 --demo "W:2,S,V,Q"
```

Every map of an installed Quake II at once (`tests/retail-playthrough.ps1`): a map report lists the maps, then each is played in its own process (`--log-file` keeps the logs apart, 4 at a time) with god mode, all weapons and the chaingun held while standing near every monster in turn; it prints a table (kills, monsters in solid, player stuck, placements without a free spot, warnings, errors, lowest FPS) and the most common warnings, and writes `summary.csv`; the games run minimized without sound:

```powershell
powershell -File tests\retail-playthrough.ps1 [-Maps base1,jail2] [-Jobs 4] [-Game rogue] [-Out test_output\retail]
```

Side by side with Yamagi Quake II (`tests/yamagi-compare.ps1`, the Windows release from yamagi.org unpacked anywhere): Yamagi plays every single-player map in one session (`-datadir` = the same installation, a generated `cmp.cfg` in `Documents\YamagiQ2\baseq2`: `map`, waits, `notarget`, `screenshot png`, `cmd help`, `screenshot png`), and our game takes the same two shots (start view, help computer) per map; `<map>_castle_1/2.png` and `<map>_yamagi_1/2.png`, our totals in `totals.csv`. The help computers' kill / secret / goal totals show whether both spawned the same monsters, secrets and goals. Our game runs minimized and silent (`--no-sound`, `--offscreen-shots`: screenshots are drawn into a framebuffer, so a minimized or covered window still saves real images); Yamagi keeps its window (sound off), `-CastleOnly` / `-YamagiOnly` redo one side.

```powershell
powershell -File tests\yamagi-compare.ps1 -Yamagi F:\yamagi\quake2-8.70a [-DataDir "F:\GOG Games\Quake II"] [-Maps base1,base2]
```

It prints `N passed, M failed` and exits with an error when something fails.

## Scripted play sessions (autotests)

`--autotest <map> <prefix> --demo "<script>"` loads a map, plays the script and quits; screenshots go to `<prefix>_1.png`, `<prefix>_2.png`... and everything else to the log. Autotests use the default options (your saved options are neither read nor changed) and turn mouse look off, so results don't depend on your machine.

```powershell
.\castle-quake2.exe --autotest demo1 shot --demo "W:1,S,K,C:9,N:3,X,W:0.2,S,Q"
.\castle-quake2.exe --autotest demo1 shot --demo @myscript.txt   # a script file: commas or one action per line
```

On Linux without a display, run under `xvfb-run -a -s "-screen 0 1600x900x24"`, as CI does.

| Action | What it does |
| --- | --- |
| `W:sec` | Wait |
| `S` | Screenshot (logs the FPS and the camera too) |
| `V` | Log the state: movers (trains: position, running / waiting), props, lasers, monsters, the gun, the player (health, position, `player stuck`) |
| `Q` | Quit |
| `BS`, `BE` | Start / end a benchmark: logs frame time percentiles, game logic time, shapes drawn and world traces |
| `X`, `H` | Fire once; toggle holding fire |
| `U`, `F`, `J` | Use; toggle the help computer; jump |
| `C:slot` | Select a weapon (1 Blaster .. 10 BFG, 11 hand grenades, 12 ion ripper, 13 phalanx, 14 traps); wait about 1 s before firing it |
| `K`, `Y` | Give everything; god mode |
| `A:deg`, `T:deg`, `P:deg` | Absolute yaw, turn, pitch |
| `M:units`, `GO:forward side seconds` | Move along the view; hold movement keys |
| `G:x y z` | Go to Quake coordinates |
| `N:i`, `I:i`, `D:i`, `R:i` | Stand near monster, item, brush entity or prop number i |
| `MV:i x y z` | Place monster i at Quake coordinates |
| `E:targetname` | Fire the entities with that targetname |
| `O:command` | Run a console command (e.g. `O:notarget`, `O:spawn monster_soldier`, `O:randmap 7`, `O:editor generate 3`) |
| `L:map` | Load a map |
| `B:key` | Press and release a key (`B:escape`, `B:down`, `B:enter`... to drive the menu) |
| `GP:lx ly rx ry lt rt`, `GP:` | Hold a virtual gamepad's sticks and triggers; release them |
| `GB:button`, `GH:button` | Press a gamepad button; hold / release one (`south`, `east`, `west`, `north`, `lb`, `rb`, `ls`, `rs`, `up`, `down`, `left`, `right`, `menu`, `view`, `share`) |
| `O:addclient`, `O:clientinput n forward side yaw [fire]`, `O:removeclient n` | Another client on the server (a player without a view; the demo shows it as a soldier), its held inputs (yaw in Quake degrees, fire 0 / 1), and leaving; `V` logs `Clients:` and each `Client n:` (position, health, snapshots, what it sees) |
| `O:clientgoto n x y z` | Puts test client n's player at a Quake origin (to line up a shot) |
| `+set port N` (and `+set ip 127.0.0.1`), `+connect 127.0.0.1:N` (before `--autotest`) | Two processes: one hosts on a UDP port, the other joins it (its autotest map is not loaded: the host's comes); the host's `V` logs `Host: K remote clients ...` and `Remote player n at ...`, the joiner's `Join: host ... frames N (B bad), the view sees P other players, ... prediction checked ..., E off by more than 1/8, origin ...`; move a joiner with `GP:` (placements like `G` / `M` don't reach the host) (CI's `host` / `join` scripts) |
| `O:addbot [skill]`, `+set bots N` (before `--autotest`) | A bot (a test client that plays by itself; skill 0..3, default the game's); `V` logs `Bot n: skill, health, weapon, enemy, goal, shots, stuck` (CI's `bots` and `botsp` scripts); `notarget` keeps bots off the view's player |
| `+set deathmatch 1` (before `--autotest`), `O:dmflags n` | Deathmatch rules for the map; `V` then logs `Deathmatch: dmflags N, frags Player 1 F, ... (the view's HUD F)`, the log has `Broadcast:` death messages, `picked up` / `respawned` items and `Player N spawns at` (CI's `dm` and `dmitems` scripts) |
| `O:clientdraw 0` / `O:clientdraw 1` | Draw the server's own models / the snapshots' (the default; `--server-draw` for a whole run; `V` logs `Client draws N models from the snapshots`) |
| `O:particles N` | Show N % of the particles (0..100; *Options → Particles*; `V` logs `Particles: N`) |
| `O:autoscale 0\|1` | Auto render scale (the log says `Auto render scale: N%` when it changes) |
| `O:waterview 0` / `1` | The warp of what is seen through water off / on (the log says `Water view: warping through N surfaces`) |
| `O:sky <name> [rotate [x y z [autorotate]]]` | Another sky until the next map; autorotate 0 holds it at `rotate` degrees (the remaster's `skyautorotate`) |
| `O:fog D [r g b [sky]]` | Draw fog of density D (the remaster's `fog_density` scale) until the next map; `O:fog off`, `O:fog map` (the log says `Fog drawn: ...` when a change has finished; `trigger_fog` logs `trigger_fog: player N fog ...`) |
| `O:dlights N` | Draw at most N dynamic lights at once (0 = none; *Options → Dynamic Lights*) |
| `O:renderscale N` | Draw the 3D view at N % of the window's resolution (`--render-scale N` for a whole run; the log says `Render scale N%: 3D view drawn at WxH`) |
| `TD:x y finger`, `TM:x y finger`, `TU:finger` | Touch down / move / up (window fractions from the bottom left; run with `--touch` to show the touch controls) |
| `IN:time yaw pitch forward side buttons [x y z]` | A recorded view and held inputs (see below) |
| `SY:0` | Don't correct a replay's drift |

The `spawn <classname> [key "value"]...` console command adds any entity in front of the player (or at `origin`), which is how entities the demo maps lack get tested; brush entities take a box from `mins` / `maxs`. CI's `ents` script spawns full-game entities this way and `xprops` The Reckoning's props (the pulsing laser, the rotating light, the viper missile, the transport, the welding sparks, the nuke).

### Recording a playthrough as a test

`record <name>` in the console restarts the map with a new player and records what you do. `stop` saves it as a demo script in the user config folder (`recordings/<name>.txt`: `~/.config/castle-quake2/` on Linux, `%LOCALAPPDATA%\castle-quake2\` on Windows) and prints the command that replays it:

```powershell
castle-quake2 --autotest demo1 bug --demo @C:\Users\me\AppData\Local\castle-quake2\recordings\bug.txt
```

What the script holds:
- one `IN:` line per change of the view or the held keys, timed on the script clock, so a slower machine doesn't fall behind;
- weapon switches, use, the help computer and console commands.

Each `IN` line also stores the player's position. On replay, the drift is logged (`Replay drift` in the `V` log), and the player is put back when more than 2 units off (after that frame's move, since the position was recorded after it), so frame-rate differences don't add up. `SY:0` turns that correction off, to reproduce a movement bug exactly. Monsters can still act differently, since their random choices depend on the frames.

Add `S` (screenshot) or `V` (state log) lines anywhere to turn the recording into a regression test.

A scripted run (autotest or benchmark) that is still going after 5 minutes ends with exit code 1 and logs `ExitWatchdog: the script did not finish within 300 s (at demo command N of M)`; `--max-time <seconds>` changes the limit (0: none). One that asked to quit but hangs at shutdown is ended 20 s later. A frame that doesn't end for 15 s is logged (`StallWatchdog: no frame for 15 s (at demo command N of M)`) with, on Linux when gdb is installed, every thread's backtrace and the main thread's stack scanned for return addresses into the game (innermost first; a stripped build shows no names: CI compiles its autotest build with `--compiler-option=-Xs-`), then `StallWatchdog: frames again after N s`; the run goes on. The console command `stall <seconds>` keeps a frame busy to try it (CI's `stall` check).

## Benchmark

```powershell
.\castle-quake2.exe --benchmark demo1 bench
```

plays a fixed tour of the map (stands near items 0, 3, 6 … 21 and turns around at each, about 15 s) and logs one line:

```
Benchmark: 1042 frames in 16.1 s, frame ms p50 15.6 p95 20.7 p99 23.6 max 25.1 mean 15.5, logic ms 1.76, shapes 67, traces 77 (0.33 ms)
```

- `frame ms`: wall time per frame (rendering included), as percentiles: p50 is the typical frame, p95 / p99 the slow ones you feel as stutter.
- `logic ms`: the game's own update per frame (movement, monsters, triggers, culling, sounds).
- `shapes`: shapes drawn per frame (about the number of draw calls).
- `traces`: world traces per frame (`TQuakeWorld.WorldTrace`: player movement, monster moves and sight, shots) and the time they took.

`--region-size <units>` (default 1024) changes the size of the world's culling regions: smaller ones cull more faces but split the texture batches into more shapes. CI's table has demo1 at 512 and 2048 too.

The demo script actions `BS` and `BE` measure any part of a script the same way. CI benchmarks the three demo maps after the autotests and shows the table in the run's summary (and `benchmark.md` in the artifact). CI draws in software, so compare its numbers only with other CI runs; on a real GPU the frame times are far lower.

## The browser build

`tests/web/smoke.js` opens the web build in headless Chromium (software WebGL), starts a game from the menu like a player (Enter on *Single Player*, Enter on the skill), waits for the map, counts the browser's frames for 5 s and saves a screenshot. It fails on a shader that doesn't compile, a WebAssembly or JavaScript exception, or no map within the time limit. The `web` workflow runs it on every build before deploying, and shows the result in the run's summary:

```
OK: map loaded at 4.9 s, 7.1 frames per second in the browser, screenshot web-smoke.png
```

Run it on a build folder (served on a local port) or on the published page:

```sh
node tests/web/smoke.js castle-engine-output/web/dist shot.png
node tests/web/smoke.js https://mariuz.github.io/castle-quake2/play/ shot.png
```

A fourth argument opens the page with settings in its address and expects that map without the menu: `node tests/web/smoke.js <dist> shot.png 300 '?map=demo2&skill=0&fps=1'` (CI runs both).

`tests/web/duel.js <dist> [shot.png] [timeout s]` serves `pages/duel.html` with the build under `play/` and checks two games on one page: the left iframe hosts demo1 in deathmatch (`?host=duel`), the right one joins it through the `BroadcastChannel` (`?connect=duel`) once the host has announced itself, and a bot plays each (`bots=both&skill=3`: `botplay` in both). Each runs a demo script (the host puts the joiner next to its own player with `playergoto` after 12 s), and the check reads both consoles until the joiner has logged two `Join:` lines that see the host's player at two positions, no join line has bad frames or prediction errors, the host logged `Remote client page-... is player 2` and `Remote player 2 at`, both games logged `View bot on` and a `View bot:` line with shots, and one bot killed the other (`Broadcast: Player n was killed by Player m`). It writes `<shot>-console.log`; CI runs it after the smoke tests.

Bots from snapshots on the desktop: CI's `botsnap` (one process: `+set botplay 3` plays the view, `addbot 3 snap` a test client, both read only their clients' snapshots; both fire, one is hurt, one killed) and the two-process `bothost` / `botjoin` (a bot in each game over UDP on 127.0.0.1; `playergoto 2` puts the joiner beside the host's player; the joiner's two `Join:` lines must show 0 bad frames and 0 prediction errors, its bot must fire, the host must log a hurt and a kill).

It writes the whole browser console next to the screenshot (`<name>-console.log`), and its `OK:` line includes the drawing resolution. CI also opens `?map=demo1&scale=0.5` and checks that it draws at 480 × 270, and that `?skill=0` arrived.

It needs Playwright (`npm install playwright`; the cloud container has it). Its frame rate is software rendering, only comparable between runs.

## Screenshot comparison

```powershell
.\castle-quake2-tests.exe --compare reference.png shot.png diff.png [limit]
```

The tool averages both images into 64 × 36 blocks and fails when the mean channel difference is above the limit (default 3). Identical runs differ by less than 1, and a 10° turn by about 6. CI compares a calm early shot of each demo map with `tests/reference/*.png`, so rendering regressions fail the build.

After an intended visual change:
1. delete the affected reference;
2. commit the one CI creates (artifact `autotest-screenshots`).

The references come from CI's software renderer, and Windows shots differ from them by up to about 4, so don't regenerate them locally.

## Map compatibility report

```powershell
.\castle-quake2.exe --map-report report.md
.\castle-quake2.exe -basedir "C:\Games\Quake2" --map-report full.md      # a full install
.\castle-quake2.exe -basedir "<dir>" -game q1q2 --map-report cotv.md      # a mod
```

The report loads every map in the loaded data and lists load times, entity counts, and the unsupported and partly supported entity classes. [`map-report-demo.md`](map-report-demo.md) is the demo's; CI fails if a demo map gets an unsupported class. Run it on the full game or a mod to see what's still missing.

## Running the CI checks locally

The `autotest` job's steps in `.github/workflows/build.yml` are plain shell. On Linux with Mesa and `xvfb-run`, you can run them from the repository root after `castle-engine compile` (and building the tests). Each step greps the log for what it expects and prints `::error::` on failure.

## Checking exported levels in another engine

See [LEVELS.md](LEVELS.md#playing-exported-levels-in-other-quake-2-engines). `CLAUDE.md` has the recipe for Yamagi Quake II under a virtual display.
