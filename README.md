# Arena Duel Multiplayer

A real-time 1v1 arena shooter for two players, written from scratch in Godot 4.7.
It ships three ways to play — offline hot-seat, listen-server host, and networked
client — all running on top of the same authoritative simulation.

![Screenshot](docs/screenshot.png)

## Why this project

Multiplayer is where most hobby projects quietly fall apart: input never arrives,
the two ends disagree about where anyone is, and a single dropped packet teleports
a player through a wall. This project is an exercise in building the plumbing
properly and then *proving* it works with tests that move real bytes over a real
socket between two real processes.

## Features

- **Three play modes over one simulation**
  - `OFFLINE` — hot-seat on one keyboard (WASD vs arrow keys)
  - `HOST` — listen server, authoritative simulation, broadcasts snapshots at 20 Hz
  - `CLIENT` — sends inputs, buffers snapshots, renders with interpolation and
    predicts its own player for instant-feeling movement
- **Server-authoritative simulation** (`scripts/sim.gd`) — fixed 20 Hz tick,
  deterministic for a given input stream, no scene or Node dependencies, so it can
  be driven directly from tests
- **Custom binary wire format** (`scripts/codec.gd`) — snapshots are a fixed 31
  bytes, inputs are 9 bytes, both well under the ~1400 byte safe-UDP threshold.
  Decode rejects anything malformed instead of guessing.
- **Client-side interpolation** with a 100 ms render delay, plus local prediction
  for your own player with reconciliation (hard snap past 96 px of error, gentle
  lerp otherwise)
- **Mirrored arena** (`scripts/arena.gd`) — procedurally built, perfectly symmetric,
  with axis-separated swept collision so players slide along walls instead of
  catching on them
- **Full match rules** — 90-second rounds, first to 5, 25 damage per hit,
  450 ms fire cooldown, 900 ms respawn delay, wall-blocking projectiles

## Controls

| Action | Player 1 | Player 2 |
| --- | --- | --- |
| Move | `W` `A` `S` `D` | Arrow keys |
| Shoot | `Space` | `Enter` |
| Back to offline | `Esc` or `F1` | |
| Host a game | `F2` | |
| Rematch | `F5` | |

The on-screen buttons (OFFLINE / HOST / JOIN) mirror the keyboard shortcuts.
Join takes any host address, defaulting to `127.0.0.1` for loopback testing.

## Layout

```
project.godot
scenes/main.tscn      Game (Node2D) + UI (CanvasLayer)
scripts/arena.gd      grid generation, circle-vs-grid collision, sliding sweep
scripts/codec.gd      binary snapshot/input codecs, 8-way direction tables
scripts/sim.gd        authoritative simulation: movement, shots, scoring, rounds
scripts/game.gd       mode switching, ENet transport, prediction, rendering
scripts/ui.gd         HUD: scores, timer, health bars, mode controls
tests/smoke.tscn      headless unit/integration suite (83 checks)
tests/net.tscn        two-process ENet integration test (host half)
tests/net_client.tscn two-process ENet integration test (client half)
tests/screenshot.tscn captures docs/screenshot.png
```

## Running

Open the project in Godot 4.7+ and run `scenes/main.tscn`, or from the CLI:

```sh
godot --path . res://scenes/main.tscn
```

To try networking locally, launch two instances and press `F2` in one and
`JOIN` in the other (leave the address at `127.0.0.1`).

## Tests

All tests are headless and exit with a meaningful status code.

```sh
# 83 checks: arena geometry, codec round-trips, simulation determinism and
# combat, round flow, client interpolation/prediction, HUD, host loopback
godot --headless --path . res://tests/smoke.tscn

# Two-process integration test: launches a second Godot process running
# tests/net_client.tscn against a live ENet server and requires bytes to have
# travelled in BOTH directions (inputs received, snapshots sent, remote player
# moved as a result)
godot --headless --path . res://tests/net.tscn

# Regenerates docs/screenshot.png from a staged firefight
godot --path . res://tests/screenshot.tscn
```

Latest results on this machine:

```
SMOKE TEST PASSED  (83 checks)
NET TEST PASSED    (5 checks)
screenshot written: res://docs/screenshot.png  (1280x720)
```

The network test is the interesting one: the parent process hosts a real server
and spawns a child Godot process as the client. The child proves the
server-to-client direction by decoding real snapshots; the parent proves the
client-to-server direction by counting input packets and observing that the
remote player actually moved under them. The child reports back through a
marker file in `user://`, since a child process's stdout is not captured.

## Design notes

**Why server-authoritative?** Letting clients simulate themselves and reconcile
afterwards is simpler to write and impossible to trust. Here the host owns every
hit, every respawn and the round clock; clients only ever *predict* their own
movement and interpolate everyone else. A cheater can smooth their own camera,
but the server decides whether the shot landed.

**Why a fixed 20 Hz tick?** Tying simulation to frame rate makes behaviour
machine-dependent and makes determinism untestable. The accumulator in
`game.gd` steps the sim in fixed `TICK_DT` slices, capped at 8 catch-up steps so
a stalled frame can never spiral.

**Why hand-rolled packets instead of Godot RPC?** `rpc()` hides the transport,
which is exactly the part worth understanding. Raw `send_bytes` over ENet keeps
the protocol in `codec.gd`, where it can be unit-tested byte for byte — including
the rejection of garbage — without a network in sight.

**The awkward corners.** `CanvasItem` never repaints on its own, so `_process`
explicitly calls `queue_redraw()` and tests assert the draw counter advances.
Warnings are treated as errors, so values flowing out of `Variant`-typed APIs are
annotated rather than inferred. And a test script that fails to parse leaves
Godot running forever with no `quit()`, so every test is syntax-checked before
it is run.

## Screenshot

![Arena duel in progress](docs/screenshot.png)
