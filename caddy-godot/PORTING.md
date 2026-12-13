# CaddySmash — Unreal → Godot port

Source of truth for the original behaviour is `../Source/CaddySmash/`.

## Run

- Play: main scene is `scenes/test_track.tscn`.
- Verify physics headlessly:

```bash
godot --headless --path caddy-godot res://tests/movement_check.tscn
```

`movement_check` asserts the ported car reproduces the Unreal tuning: top speed,
0→20 time, drift/grip steering rates, lateral friction retention, reverse
steering hysteresis, control lock, arcade wall glide, the attack cone
transition, the swing clash, impact tiers, and the knockback/stagger reactions.
It
exits non-zero on failure. Pass `-- --verbose-checks` to log each check to
`user://check_progress.log` as it starts, which is how you locate a hang —
Godot's stdout is block-buffered when piped, so `print` shows nothing until exit.

**If a headless run hangs at idle memory with no output, the `.godot` cache is
missing or broken.** Without it `class_name` types do not resolve, and the
runtime sits in its main loop forever instead of reporting anything. Rebuild it:

```bash
godot --headless --editor --quit --path caddy-godot
```

## Controls

The game boots into the join screen (`scenes/join_screen.tscn`). Up to four
players claim a seat, one per device, then any of them starts the match.

| | Keyboard | Gamepad |
|---|---|---|
| Join / leave a seat | Enter / Esc | A / B |
| Start the match | Space | START |
| Move intent (aim) | WASD | Left stick |
| Accelerate | Shift | RT, A |
| Brake / reverse | Q | LT, B |
| Light attack / swat (tap; hold is reserved for the heavy) | Space | X |
| Grip (tuning aid) | J | LB |
| Debug menu | F1 | |
| Hitbox overlay (attack cones and hurtboxes) | F4 | |
| Next / previous handling preset | F2 / F3 | |
| Toggle fullscreen | F11 / Alt+Enter | |
| Reset the whole field (revives everyone) | R | |

## Handling presets

Port of the runtime tuning presets on `ACaddyVehiclePawn`, which Unreal cycled
through `caddy.vehicle.tuning.next` / `.prev` / `.set`. Bound to **F2/F3** here,
with the active preset shown bottom-right.

Five presets in `resources/tuning/presets/`, ordered snappiest to heaviest. **Top
speed is held at 22 m/s across all of them** so the only variable is how long the
car takes to get there; brake and coast scale with acceleration so momentum keeps
a consistent weight.

| preset | accel | distance to HIGH momentum |
|---|---|---|
| Stock | 62 (6.3 g) | 3.2 m |
| Quick | 45 (4.6 g) | 4.2 m |
| Balanced | 32 (3.3 g) | 6.2 m |
| Weighty | 24 (2.4 g) | 8.4 m |
| Heavy | 18 (1.8 g) | 11.7 m |

Distance-to-HIGH is the number that matters: below it a car cannot win a contest.
The arena is 38 m across, so Stock reaches top tier in 8% of it — which is why
almost every fight resolved as a CLASH and the momentum rule rarely decided
anything. Regenerate the table after any change with
`res://tests/acceleration_probe.tscn`.

The switcher applies the preset to **every** car, since comparing feel only means
something if both sides of a fight are on the same numbers. The debug menu
rebinds its Handling tab when a preset changes, or it would go on editing a
resource no car is using.

## Local multiplayer

`scripts/input/input_device.gd` polls one keyboard or one gamepad **directly** —
`Input.get_joy_axis(device_id, ...)`, `Input.is_physical_key_pressed(...)`.

This replaced the InputMap for gameplay, and it had to. InputMap actions
aggregate every connected device: `Input.get_action_strength("caddy_accelerate")`
is true when *any* pad pulls a trigger, so there is no way to ask what player 2
is doing. The InputMap now only carries `caddy_debug_toggle` and `caddy_reset`,
where aggregation is the behaviour you want.

The join screen writes to the `PlayerRoster` autoload, which survives the scene
change into `scenes/arena_match.tscn`. `MatchManager` reads the roster, spawns a
car per seat at the arena's spawn ring, assigns each driver its device, and tints
the body with the seat colour. Running `arena_match.tscn` directly still works:
an empty roster falls back to a single keyboard player.

**One shared camera, not split screen**, and in the match it is fixed rather than
chasing: `center_bias = 1` locks the shot to the arena centre, `base_pitch_deg =
-85` makes it near top-down, and `fit_ground_radius` solves the arm length so the
whole arena sits in the vertical FOV. In that mode the speed and spread offsets
and the look-ahead are all suppressed on purpose — every one of them makes the
frame breathe, which is the opposite of a steady shot.

Because the framing is solved from `fit_ground_radius`, **how big the cars look
is set by the arena size**. Shrink `Arena.radius` and drop `fit_ground_radius` to
match (keep it ~15% larger so the wall stays visible) to get closer still.

The rig still supports the chase behaviour: with `center_bias = 0` and
`fit_ground_radius = 0` it is the original single-player camera, look-ahead and
lateral roll included, which is what `test_track.tscn` uses.

Keyboard accelerate is **Shift only**: the attack took Space, and the two
cannot share a key.

## Online multiplayer (Steam)

Press **Y / O** on the join screen to open `scenes/online_lobby.tscn`. Host
creates a friends-only Steam lobby; friends join through an overlay invite,
"Join Game" on the Steam friends list, the lobby's "Friends playing" button, or
by pasting the lobby code. The host presses **Start match**; **Backspace** (host)
takes everyone back to the lobby. Everything lives in `scripts/networking/`.

Transport is GodotSteam's built-in `SteamMultiplayerPeer`, bound to the lobby
with `host_with_lobby` / `connect_to_lobby`. Traffic rides Steam Datagram
Relay, so there is no port forwarding and no NAT setup. `no_nagle` is on so a
small packet goes out the tick it is written instead of being batched.

**Host-authoritative with client-side prediction** (`net_match_sync.gd`):

- The host simulates every car. Remote cars are driven through the ordinary
  `PlayerVehicleDriver`, fed by a `NetworkInputDevice` that holds the owner's
  newest input frame, so nothing on the vehicle side knows about the network.
- The host sends a snapshot of every car each physics tick (60 Hz, ~50 bytes
  per car, packed floats, unreliable).
- **Your own car is predicted**: it simulates locally from your input the same
  tick you press it. Each snapshot carries the input tick the host last
  consumed for you; the client compares the host's state with its own recorded
  state for that tick and eases the difference out (`correction_rate`), or
  snaps past `snap_distance`. History newer than the ack is shifted by the same
  correction, or the next snapshot would correct the same error twice.
- **Everyone else's car is a puppet**: simulation off, drawn
  `interpolation_delay_ticks` (3, ~50 ms) behind the newest snapshot, coasting
  on velocity for up to `extrapolation_limit_ticks` when packets stop.
- **Only the host scores.** `ClashArbiter.report` returns early when
  `multiplayer.is_server()` is false. Offline the default peer counts as the
  server, so the couch game and every test are unaffected. The host broadcasts
  contests (clients re-emit `contest_resolved`, so `ImpactFx` plays hit stop,
  shake and shockwave exactly as offline), impacts (the owning client replays
  knockback and stagger on its predicted car via `VehicleCombat.apply_reactions`)
  and eliminations. Health comes from the snapshots through
  `set_network_health`, which never emits `destroyed`.
- Nobody drives until every machine has loaded the arena, or 10 s pass.

**Confirm a controller first.** The online screen opens on a prompt: press **A**
on the pad you'll play with, or **Enter** for the keyboard. Host, Join, the
lobby-code box and the Friends-playing buttons stay disabled until then. That
device — and only that device — drives this machine's car. **Change controller**
redoes it any time before the match starts; the choice is kept for the rest of
the run, so it is one press per launch.

- A Steam invite, "Join Game" from the friends list, or a `+connect_lobby`
  launch that arrives before confirming is **held** (`pending_lobby_id`), shown
  as "Joining <name>'s lobby once you confirm", and joined on the confirming
  press. This replaced a keyboard default that left friends arriving from an
  invite — who never see the join screen — unable to use their pad.
- Pressing O / Y on the join screen only opens the online screen; it does not
  choose the device.
- The confirmed pad is remembered by GUID and name as well as joypad id. A pad
  that reconnects, or that Steam Input swaps for a virtual one, comes back under
  a new id and is re-linked automatically — mid-match too, because the online
  roster shares the same `InputDevice` object. Two identical pads share a GUID,
  so with both plugged in whichever reconnects first is taken.
- If the confirmed pad is unplugged the lobby says so; the host is not blocked
  from starting.
- Buttons on the online screen are mouse-only (`FOCUS_NONE`). A focused button
  is also pressed by A or Enter — the very presses that confirm — so "Change
  controller" would otherwise re-fire on the confirming press.

**A pad the game cannot see.** The online screen lists the controllers the game
can see, and the log (`user://logs/godot.log`) records them at startup, on every
connect/disconnect, and on each confirmation. If a pad is plugged in but the list
says *none*, Steam Input has it: the game runs as app 480, so Steam applies
Spacewar's controller settings. Fix it on that machine: Steam → Library →
Spacewar → Properties → Controller → **Disable Steam Input** (or turn off that
controller type in Steam → Settings → Controller), then restart the game.

Testing notes:

- App id is still **480 (Spacewar)**. Everyone needs Steam running and signed
  in, and your friends' Steam status will say "Spacewar". Lobbies are tagged
  `game=caddy_smash` so a stranger's Spacewar lobby is rejected.
- Friends need an exported build of the same commit. Two copies on one PC
  cannot test this: Steam allows one signed-in user per machine.
- Tuning is **host-only** online: the host's debug-menu edits and F2/F3 presets
  reach every machine, and clients are view-only. See
  [Tuning online](#tuning-online).

## Feel layer

`scripts/vehicle/vehicle_feel.gd` is the port of `UCaddyVehicleFeelComponent`.
Everything it does is applied to the `Visual` node inside `vehicle.tscn`, which
holds the meshes — the collision body and all the physics above it are never
touched. A harness check asserts exactly that.

Two continuous layers ease toward a target every frame (acceleration
squash/stretch, lateral lean, engine idle wobble). Two one-shot layers run an
eased envelope and add on top:

- **Swing** — a stretch along the length axis fired when the attack's cone goes
  live (not on wind-up, so it reads as the swat connecting), a heavy popping
  harder than a light. The anticipation squash and tail-swing wiggle that used
  to build over the dash's charge are now driven by `VehicleAttack.hold_alpha()`
  — the hold toward the **heavy**. The light swat has a 0.06 s wind-up with
  nothing to charge, so with no heavy configured that layer sits dormant at
  zero. Its tuned values are kept rather than deleted for exactly that reason.
- **Impact** — squash along whichever local axis took the hit, bulging across it,
  plus a position and rotation kick. The hit direction is stored in *local* space
  so the squash follows the body as it spins out.

**Nothing is linear.** `scripts/util/easing.gd` holds the curves, and the harness
verifies each one departs from the straight line between its endpoints, that the
pulse envelopes start and end at rest, and that `out_back`/`pulse_back` overshoot
— that overshoot is what gives a hit its snap. Every effect also takes an
optional `Curve` override in `FeelTuning`, mirroring how UE exposed `UCurveFloat`
with an analytic fallback.

## Momentum contest

Car-on-car impacts are decided by an explicit, visible rule rather than by tick
order. Every car sits in one of three momentum states
(`scripts/combat/vehicle_momentum.gd`); **the higher state wins the contest
outright and is handed nothing at all**, and equal states are a CLASH where both
sides are shoved and spin out.

What a contest decides is **who gets shoved**, not who takes damage: collisions
deal none (see “Collisions do not damage” below). The winner plows through while
the loser is knocked back and spun, so the momentum tier is now a knockback
modifier and a positioning tool rather than a damage multiplier.

Momentum = speed picks a base tier and a genuine slide raises it one. **Nothing
forces the top any more**: the brake-dash used to, and the light attack that
replaced it deliberately grants no momentum, so being dangerous to collide with
is now purely a function of how you are driving. A parked car swinging stays at
LOW, and the harness asserts it. It uses **lateral slip, not `is_drifting`** — with grip unheld,
the default and the shipping feel, `is_drifting` is always true and says nothing
about commitment. The same flaw was quietly making the 1.1x
`drifting_impact_multiplier` a constant on every hit ever landed; that is fixed by
populating `VehicleCollisionEvent.is_drifting` from real slip.

The tier is deliberately sticky — hysteresis on the way down plus a minimum dwell
time — because a flickering state makes the outline strobe and the rule feel
arbitrary.

### Why ClashArbiter exists

Collisions used to be resolved by whichever car's `_physics_process` ran first,
which is tree order, which is spawn order, which is **player number**.
`_handle_blocking_collision` rewrites its own velocity while resolving, so the
second car swept into an opponent already slowed and turned. Measured on a
symmetric head-on: the first-moving car scored on 44.0 m/s of closing speed and
the other on 14.2 — a deterministic **3.1x advantage to P1**.

`scripts/combat/clash_arbiter.gd` (autoload) fixes it by snapshotting every car's
velocity at `process_physics_priority = -100`, before anything has moved, and
resolving each pair exactly once per frame from that snapshot. Closing speed
becomes a property of the crash rather than of the tick order. Scoring still runs
through each car's own `ImpactAdjudicator.adjudicate()` — only the closing speed
is corrected — and the per-attacker cooldown moved to a per-pair one.

`tests/head_on_probe.gd` is the standing proof: it runs the same crash in both
orders and both must report identical damage.

The arbiter re-emits `impact_dealt` once per resolution so the debug readout keeps
working, and `ImpactFx` ignores vehicle-target impacts on that signal — it drives
car effects from `contest_resolved` instead. Handling both would fire hit stop,
shake and VFX twice per crash.

### Readability

Each tier gets a signature nothing else shares, so the state is legible before
the crash rather than after it:

| | outline | trail | extras |
|---|---|---|---|
| **LOW** | none | **none, even mid-slide** | — |
| **MID** | steady, tier colour | **always, even driving straight** | — |
| **HIGH** | exaggerated (2.4x) + pulsing | always, strongest | tire sparks |

The trail is gated on **momentum, not on sliding** — it has to agree with the
outline, so a sliding LOW car lays nothing down and a straight-line MID car does.
Slip still modulates width and brightness *within* a tier.

The inverted-hull outline in `VehicleFeel` serves both jobs: an
impact flash combines by taking whichever of the two is stronger, so a hit always
reads and momentum never masks it. On resolution the shockwave takes the winner's
player colour, and a CLASH gets the heaviest freeze in the game.

## Slowing down

Deceleration used to act along the nose only: coast, brake and `linear_drag` all
applied to the forward component, and lateral velocity's single sink was
`lateral_friction` (2.5/s, the default drifty state). The moment velocity pointed
sideways, **releasing the throttle did nothing and the brake did nothing** — the
car glided sideways for over two seconds with no input able to stop it. Faithful
to Unreal, but at 729 deg/s steering a car reaches 90 degrees off its nose in
0.2 s, which turned a subtle bias into the dominant behaviour.

Two tunables fix it without losing drift:

- `off_throttle_lateral_friction` (6.0) replaces the drift value while the
  throttle is released. Drift persists **under power**, which is the game; it
  scrubs when you let go, which is what a player expects.
- `brake_lateral_scrub` (0.7) applies that share of `brake_deceleration` to
  sideways momentum. A brake that cannot stop a slide is not a brake.

Separately, brake doubles as reverse, and with nothing to stop it crossing zero,
braking to a stop ran straight through into full-speed reverse — worse since
`max_reverse_speed` became 22. `reverse_arm_seconds` (0.25) makes the car sit at
rest before reverse thrust engages, so "stop" means stop; holding the brake past
the dwell still reverses. Existing reverse momentum is left alone during the
dwell, so a knockback still rolls.

`tests/coast_probe.tscn` reproduces all five cases and prints the angle between
velocity and the nose; `_check_sideways_deceleration` guards it in the suite.

## Light attack

The brake-dash is **removed**. In its place, on the same node slot and the same
button, is a cone attack: `scripts/combat/vehicle_attack.gd`.

Why this is a bigger change than a swap: the dash never dealt damage. It pinned
the car to HIGH momentum (`dash_forces_high`) and multiplied collision score
(`skill_dash_impact_multiplier`), then let the contest do the work — mobility
that won fights indirectly. The swat does the opposite. It deals damage directly
and grants **no** momentum, so a cornered car has an answer to someone circling
at speed instead of needing more speed of its own.

`STARTUP → ACTIVE → RECOVERY`, run over an `AttackMove` resource. The state
machine knows nothing about light or heavy beyond which resource it was handed,
which is what makes the heavy a resource rather than a rewrite.

| | light (`attack_default.tres`) |
|---|---|
| reach | 3.8 m from the car's **centre** (body is 2.3 m, so ~2.65 m past the bumper) |
| cone | ±60°, a 120° sweep off the nose |
| area | from the bumper (`inner_reach` 1.15 m) out to the reach, across the cone |
| hurtbox | the car's real collision box, 1.4 × 2.3 m, rotated with it |
| wall | bounces the swinger off a wall in reach, LIGHT tier, once per swing |
| startup / active / recovery | 0.06 / 0.09 / 0.14 s |
| cooldown | 0.32 s on top of recovery |
| damage | 50, i.e. 20 clean swats against the default 1000 max_health |
| reaction | borrows the LIGHT tier's knockback; no stagger, matching `stagger_on_light` |

Five things worth knowing:

- **Hits are shape against shape.** `scripts/combat/attack_area.gd` builds the
  attack area (an annular sector, bumper to reach) and the target's hurtbox
  (its real `BoxShape3D`, rotated with the car), and a hit is the two
  overlapping — `Geometry2D.intersect_polygons`, which clips exactly and works
  on integers inside, so a prediction rewind gets the same answer. The hit's
  position is the centre of that overlap, which is where the sparks land.
  History: the cone first tested only the target's centre point, so the slash
  could visibly cover a car and still miss; then a 0.7 m circle, which was
  too short at the nose and tail of a 2.3 m car. A car nose-on at 4.7 m is
  now hit and the same car side-on is not, which only a box gets right.
  `AttackTuning.hurtbox_padding` grows the box for a more forgiving swat.
- **The cone is measured against the facing captured at swing start**, not live
  facing, so the hitbox cannot be steered around mid-swing.
- **Targets are found by walking the `vehicles` group**, not by sweeping a shape.
  A prediction rewind re-runs these same frames and has to reach the same answer,
  and a group walk is deterministic where a physics query is not guaranteed to be.
- **Each car is hit at most once per swing.** Without the already-hit set the cone
  would deal its damage on every frame it stayed live and delete a car instantly.
- **A hit is an `ImpactEvent`** — the same type a collision produces — handed to
  the target's `VehicleCombat`. That is deliberate: the tuned knockback, stagger
  and Smash-style DI all apply with no second code path. `effective_normal_speed`
  and `impact_score` stay 0, because a swing has no closing speed and the move
  states its damage outright instead of deriving it from one.

Only the host deals the damage, mirroring `ClashArbiter.report`; clients run the
swing locally for the feel layer and HUD and take health from snapshots.

### Light on press, heavy on hold

Deadlock's melee shape. The light fires **on press**, so a swat costs no input
latency; holding past `hold_seconds_for_heavy` (0.22) is what asks for the heavy,
which fires on release.

The consequence, stated plainly because it is a design call and not an oversight:
**a heavy is always preceded by its light.** Moving the light to release would fix
that at the cost of making every swat 0.22 s later. That is a call worth making
when the heavy's numbers exist, not before — so `tuning.heavy` ships as `null`,
and with no heavy configured a hold does nothing beyond the light that already
fired. The harness proves the heavy path anyway, by configuring one at runtime
and checking it runs through the same state machine.

A press that cannot fire yet is buffered for `input_buffer_seconds` (0.12) rather
than dropped, so mashing at the end of recovery still connects.

### Collisions do not damage

`ImpactTuning.enable_collision_damage` is **off**. Crashing into someone still
fires the event, still scores a tier, still shoves, still staggers and still
settles the momentum contest — it just never takes health. The swat is the only
source of damage in the game.

**The shove scales with closing speed.** It used to read the tier table, and
the tier is scored off closing speed with HEAVY starting at 9.8 m/s — two cars
at 5 m/s each. So nearly every real bump got the heavy shove, 13.2 m/s held for
0.4 s, **~5.3 m whatever the speed**. Collisions now ramp instead
(`CombatTuning`, "Knockback - Collisions"):

| closing speed | shove |
|---|---|
| 4 m/s | 0.41 m |
| 8 m/s | 0.67 m |
| 15 m/s | 1.25 m |
| 25 m/s | 2.39 m |
| 28 m/s and up | 2.80 m (cap) |

Speed ramps 3 → 10 m/s and duration 0.12 → 0.28 s between 3 and 28 m/s of
closing, so the shove (speed × duration) grows faster than linearly: gentle
bumps stay gentle and only real rams travel. One car at top speed into a parked
car closes at 22 m/s. `ImpactEvent.from_collision` is what routes a bump onto
the ramp; swats, clashes and wall bounces still read the tier tables, and the
tier still picks a bump's carry and stagger.

Online, `_rpc_impact` now carries the closing speed, the collision flag and
the forced direction, so the owner launches on the host's numbers from the
first frame instead of the tier table until the DI answer corrects it.

This changed less than it sounds like. Collision damage was already nearly
irrelevant against 1000 health: a 10 m/s light hit dealt
`10 × 1.2 × 0.65 ≈ 7.8`, so ~128 of them per kill. Collisions were never killing
anyone; the swat is the first thing in the game that actually can.

What it touched:

- **`ImpactAdjudicator.adjudicate`** computes no damage, and the
  `require_positive_final_damage` gate is skipped with it — with nothing to deal,
  that gate would have rejected every hit, so a collision now qualifies on its
  score alone. The ported UE formula is kept dormant rather than deleted: one
  checkbox brings it back, and the harness asserts that it returns the same
  22.32 hp it always did for a 12 m/s heavy.
- **`ClashArbiter`'s damage ratios are dormant.** `winner_damage_ratio` and
  `clash_damage_ratio` scale a figure that is now zero. The winner is spared
  because it is handed no *reactions*, which is the whole of its reward.
- **`VehicleCombat.impact_applied`** is new, and online reaction replay now hangs
  off it instead of `damage_taken`. This was the one real break: the host told
  clients to replay a knockback whenever a car *lost health*, so with collisions
  dealing none, no client would ever have seen a collision shove its own car.

The checks for the contest moved with it — they read knockback rather than
health, because knockback is what the contest now produces.

### Swinging into a wall

A swing whose cone reaches a wall **bounces the swinger off it**: a knockback
straight out along the wall's normal, borrowed from the move's `wall_bounce_tier`
(LIGHT by default: 6.2 m/s for 0.12 s), no damage, no stagger. Once per swing,
and it ends the swing and charges the cooldown, like a clash — otherwise a
free re-swing would turn a wall into a trampoline.

Walls are found with seven rays fanned across the cone at the car's own height,
rather than the group walk cars use, because walls are physics geometry rather
than a group. They are static, so a prediction rewind still reaches the same
answer. Cars are excluded from the rays — they are the car scan's business — and
the car scan runs first, so a car pinned against a wall still takes the hit
before the swinger bounces away. The bounce gets a light beat in `ImpactFx`
(`swing_wall_emphasis_scale`, 0.6) so it reads as a strike landing rather than
the car glitching backwards.

A bounce has no attacker to be launched away from, so `ImpactEvent` gained
`knockback_direction`, which overrides the away-from-attacker launch when set.

### Hitbox overlay (F4)

`scripts/debug/hitbox_debug.gd`, autoload `HitboxDebug`. Every shape comes from
`AttackArea`, the same geometry the hit scan and the draw check test, so what
is drawn is exactly what is tested:

- **attack areas** — along the captured swing direction while a swing runs,
  along the nose while idle, so the idle outline previews where a swing would
  land. Dim while ready, amber in the wind-up, red while live, grey in recovery.
- **hurtboxes** — each car's real collision box, **red while it sits inside
  someone's live area**, through the same `contact_point` the scan calls. That
  is the point of it: a miss can be told apart from a hit that should have
  landed.
- **draws** — where two committed areas overlap, outlined in white. That
  overlap is a draw, and its centre is where both cars bounce from.

Lines are thin flat quads rather than `PRIMITIVE_LINES`, which draw one pixel
wide and vanish at the arena camera's 14 m, and they are drawn without depth
test so nothing on the floor hides them. `tests/swing_arc_probe.tscn` renders
it in the real arena as `user://swing_arc_probe/hitboxes.png`.

### Swing against swing

Two swings whose **attack areas overlap** are a **draw** (called a clash in the
code): neither lands, neither takes damage, both freeze, then each bounces away
from where the areas met. Boomerang Fu resolves melee the same way, and it is
what stops the swat being a pure race — closing on someone who is also swinging
costs you the ground you just took instead of handing 50 hp to whoever pressed
first.

The rule is the two areas meeting, nothing more — `VehicleAttack._check_clash`,
run before the hit scan on every live frame, so a draw always beats a hit. It
used to need each car's *body* inside the other's cone, which meant two swats
thrown from 6 m apart overlapped visibly in the middle and did nothing at all.
Now they draw.

- Both swings must be **committed** — `is_committed()`, wind-up *or* live.
- **The bounce leaves from the contact point**, the centre of the overlap, via
  `ImpactEvent.knockback_direction`. Nose to nose that is straight apart; a
  glancing draw sends each car off at the angle the areas met at (12.5° off
  the straight line in the harness's glancing case).
- **The areas start at the bumper**, not the car's centre. With the area
  reaching back to the centre, a car swinging *away* from someone right behind
  it would draw instead of being hit. Starting at the bumper keeps that to
  point-blank only: a swinger whose centre is within 2.65 m of the attacker's
  — a bumper gap under 0.35 m — still overlaps and draws. Past that, a swat
  from behind lands in full.

**How a draw looks** is deliberately nothing like a hit (`ImpactFx`, "Draw"
group): a hit is a warm spiky ring that expands; a draw is a cold white
**clank glint**, a star of thin blades that flares and pinches out, plus cold
sparks. Both cars and both slashes **freeze** for `clash_freeze` (0.14 s,
against a light swat's 0.03) — each slash holds where it met the other blade
instead of sweeping through it (`SwingArc.interrupt`). The glint runs on real
time so it flares *through* the freeze; the knockback starts underneath the
freeze, so the bounce is what ends it.

Two details that are not arbitrary:

- **Committed, not striking.** Using the live cone only would have made the clash
  almost unreachable and tick-order-dependent. Two cars pressing on the same
  frame both go live on the same frame, and whichever `_physics_process` ran
  first would simply hit the other out of its wind-up — tree order, which is
  spawn order, which is player number. Exactly the bias `ClashArbiter` exists to
  keep out of collisions. Counting the wind-up makes the window symmetric and
  roughly ±0.08 s wide, which is a window a player can actually aim for.
- **A clash charges both cooldowns.** `abort_to_ready` deliberately leaves
  cooldowns alone, so the clash sets them itself. Without that, two players
  leaning on the button would clash again on the very next frame, forever.

The push borrows `AttackTuning.clash_reaction_tier` (MEDIUM by default, so a
clash pops harder than a light swat connecting) from the same `CombatTuning`
knockback tables everything else uses, and it goes through `receive_impact`, so
the tuned speed, duration, carry and DI all apply. No stagger: a clash is a
stand-off, not a punish, and spinning both cars out would read as a double loss
rather than a reset.

Both swings end inside the clash itself rather than waiting for the knockback to
interrupt them, so a client — which predicts the swing but leaves the shove to
the host — sees the swing stop at the same moment the host does.

## Combat pacing

`tests/combat_probe.tscn` reports, per tier, the input lock, the distance
knockback actually moves the victim, and how long the attacker needs to re-close
that gap at top speed. The last column — lock minus re-close — is what decides
whether hits chain for free.

The first measurement showed every tier was a free chain (0.32 / 0.48 / 0.67 s of
spare time), because knockback moved the victim 0.7-3.0 m while the lock ran
0.35-0.80 s, and 3 m is nothing at 22 m/s. **Both halves have to move**: a shorter
lock alone still chains.

Current values (locks 0.20 / 0.25 / 0.40 s, knockback 0.75 / 2.4 / 5.4 m) leave
windows of **0.17 / 0.14 / 0.16 s** — roughly a quarter of what it was.

Two things to know about them. The probe is a best case for the attacker: it
assumes they are already at top speed on a straight line back, where a real
exchange has redirected them through the arcade glide, so the practical window is
tighter. And the window is currently **flat across tiers** rather than scaling
with hit size — a light tap chains about as readily as a heavy slam, because
light knockback is only 0.75 m. Worth revisiting if small hits start to feel
cheap; re-run the probe after any change.

### Knockback and directional influence

The loser of a contest (both cars on a CLASH) is shoved away from the attacker,
centre to centre, at the tier's `*_knockback_speed` for `*_knockback_duration`,
then left rolling at `speed × *_knockback_carry`.

**Attacker momentum** bends that direction along the attacker's path
(`VehicleCombat._blend_attacker_momentum`):
`direction = (1 − w) × away + w × path`, with
`w = knockback_momentum_blend × (attacker speed ÷ its top speed)`.

- Only angled hits change. Head-on and rear-end hits are untouched, since the
  attacker's path already points away. A full-speed 90° sideswipe at the
  default 0.35 launches ~28° along the attacker's path; at half speed, ~12°.
- It never pulls the car toward the attacker: any part of the attacker's travel
  pointing back at it (reversing away, passing the far side) is dropped.
- The attacker's velocity is ClashArbiter's frame-start snapshot, taken before
  the collision rewrote it.
- 0 skips the blend entirely — the launch is exactly centre to centre.

The hit player then bends the result with **Smash Bros-style DI**
(`VehicleCombat._apply_directional_influence`):

- Only the stick's component **across** the launch counts: it rotates the
  launch toward the stick by up to `knockback_di_max_angle_deg` (18°, Smash's
  value). Holding along the launch, toward or away, rotates nothing. A stick
  under `knockback_di_dead_zone` (0.3) is ignored.
- It is read **once, when hitlag ends** — the first tick after the hit-stop
  freeze — not on the frame of contact, so the freeze is the window to choose.
  Moving the stick later in the shove changes nothing.
- Optional launch speed influence, `knockback_di_speed_scale` (default 0, off):
  holding away launches up to that fraction farther, toward that much shorter.
- A staggered car's controls are locked, so DI cannot read `move_intent`, which
  the lock zeroes. `ArcadeVehicle.stick_intent` records the stick regardless.
- Online the host's DI is authoritative: the owner applies DI from its own stick
  for an immediate response, then the host's `knockback_redirected` result
  replaces it via `override_knockback`. The host always announces the result,
  even when DI changed nothing, so an owner who DI'd differently is corrected.

## Hit emphasis

Three systems layered on top of the mesh deformation, all scaled by impact tier.
A swat and a swing clash get the same treatment a collision does — see “What
doses the emphasis” below.

- **`scripts/fx/hit_stop.gd`** (autoload `HitStop`) — a near-freeze followed by an
  eased slow-motion tail. It must be a single owner: four cars colliding in one
  frame would each write `Engine.time_scale` and the last would win, so requests
  merge instead — strongest freeze, longest slow. It runs on real time from
  `Time.get_ticks_usec()`, because the frame delta is itself scaled by what it
  sets and would stretch the freeze indefinitely.
- **Camera shake** — trauma on `VehicleCameraRig`, squared before use so small
  knocks stay subtle and big ones spike. Driven by `FastNoiseLite`, not per-frame
  random, which strobes and reads as a broken frame rather than an impact.
- **`scripts/fx/impact_vfx.gd`** — spark burst plus a **spiky** star ring, built
  in code and self-freeing. The ring is deliberately short and front-loaded: it
  starts already at readable size, snaps outward on an exponential ease-out, then
  holds its brightness and drops out late (`EASE_IN` on alpha). A slow, evenly
  fading ring reads as a bubble rather than a hit. `spiky_ring_mesh` builds a flat
  band with alternating spike and notch radii, directly in the XZ plane so it
  needs no rotation.

**The car swells on impact, it does not shrink.** The original port squashed it,
which reads as the car *losing* rather than as it landing a hit. `impact_inflate`
grows every axis and `impact_directional_bias` keeps the hit direction legible by
growing the struck axis least. An inverted-hull outline flashes with the same
envelope — built as separate mesh copies rather than a `next_pass`, because
`MatchManager` replaces the body material to tint each player and would drop it.

**Drift trails** (`scripts/fx/drift_trail.gd`) lay glowing skid ribbons from the
rear wheels once lateral slip passes `slip_threshold`. Rebuilt each frame as an
`ImmediateMesh`, sampled per metre travelled rather than per frame, `top_level`
so the ribbon stays in world space instead of dragging behind the car. Tinted
with the player colour, so a trail identifies its owner.

**Charge anticipation** builds three things together off charge alpha, all through
an ease so they load late: the body compresses, it shudders in time with the
wiggle, and the wiggle itself accelerates from `charge_wiggle_base_hz` to
`charge_wiggle_max_hz`. The tail swing yaws the body and shoves it laterally
*against* that yaw, so the nose stays roughly planted and the back end swings.

### What doses the emphasis

`ImpactFx` doses all of it, once per hit, from four sources:

| source | weight |
|---|---|
| `ClashArbiter.contest_resolved` | full, scaled by closing speed and by who lost |
| `VehicleAttack.swing_connected` | full, scaled by the move's reaction tier × `swing_emphasis_scale` |
| `VehicleAttack.swing_clashed` | its own beat: `clash_freeze` 0.14 s, clank glint, cold sparks, slashes held |
| `ArcadeVehicle.blocking_collision` | sparks and a little shake — a wall scrape must never freeze the match |

`ImpactAdjudicator.impact_dealt` is **not** a fifth source. It is the
notification bus: `ClashArbiter._announce` and `VehicleAttack._announce` both
re-emit it so the debug readout sees every hit, and `ImpactFx._on_impact_dealt`
skips car targets so the emphasis is never dosed twice. Keep that in mind before
hanging anything that *acts* off `impact_dealt`.

Once-per-hit is handled differently for each, because the signals differ in
shape:

- `contest_resolved` is global and reaches **every** car's `ImpactFx`, so it is
  gated with `if vehicle != first`.
- `swing_connected` fires only on the **attacker**, so it needs no gate — but
  the car that took the swat cannot hear it, so the attacker reaches across via
  `_fx_for(target).play_body_impact(...)` to deform it. The attacker also feels
  its own swat, at `swing_attacker_pulse_scale` (0.3) of the target's.
- `swing_clashed` fires on **both** cars, so the global beat is gated to the
  lower instance id. Each car still deforms on its own mesh, away from the point
  between them.

A swing has no closing speed, so `swing_pulse_speed` / `clash_pulse_speed` give
the deformation layer an equivalent one, in m/s against the same
`impact_speed_for_max_pulse` (12) a collision reads against.

Online, the host broadcasts both (`_rpc_swing`, `_rpc_swing_clash`) the way
`_rpc_contest` already does for collisions, because only the host runs cone
detection for every car — without them a client would watch a remote player's
swat land in silence. The owner predicted its own swing and already played the
emphasis, so each rpc skips the slots that did.

## Debug menu

`scripts/debug/debug_menu.gd`, toggled with **F1**. Unreal's
`UCaddyVehicleDebugPanelProvider` was read-only — it gathered label/value rows for
Core, Input, Tuning, Feel, Skill, Camera, Collision and DebugDraw. Same areas
here, but the tuning tabs are **editable and saveable**, which the Unreal version
could not do.

`TuningPanel` builds its rows by reflection over a Resource's
`get_property_list()`, so any new `@export` in a tuning script appears with no
extra work, `@export_group` becomes a section header, and `@export_range` supplies
the spin box bounds. Edits write to the Resource immediately, and every car shares
that instance, so a dragged value is felt at once.

- **Dirty state** — any value differing from the last saved state is bold and
  amber, shows its previous value inline, and marks its tab with `*`.
- **Save** — pops a confirm dialog listing every pending change as
  `property: old -> new`, then writes each changed Resource back to its `.tres`.
  In an exported build it writes the overrides file instead (below).
- **Revert** — restores every edited value from the baseline.
- **Copy changes** — puts every value that differs from the shipped `.tres`
  files on the clipboard, grouped by file, ready to paste back into them.
- **Reset overrides** — builds only: deletes the overrides file and returns to
  the shipped values.

### Tuning in exported builds

An exported build cannot write its own `.tres` files: `res://` is read-only, and
this project's export packs it inside the `.exe` (`embed_pck=true`). So
`scripts/debug/tuning_overrides.gd` (autoload `TuningOverrides`) saves to
`user://tuning_overrides.cfg` — on Windows
`%APPDATA%\Godot\app_userdata\Caddy_Godot\` — and **loads it automatically at
startup**. Only changed values are stored, per tuning file and property.

- Running from the editor, Save still writes the `.tres` files and the
  overrides file is **never loaded**. The editor and builds share the same
  `user://` folder, so it has to skip the file rather than just not write it;
  otherwise a build's experiments would leak into development.
- A build on saved overrides says so: the bottom-right handling label shows
  "N saved tuning overrides active", and so does the F1 menu.
- To make a session's numbers permanent: **Copy changes**, paste them into the
  `.tres` files, commit, then **Reset overrides** in the build.
- `TuningOverrides` loads every tuning file at startup to record its shipped
  values before anything edits them, and keeps them referenced so the cars get
  the same instances from the resource cache. **A new tuning `.tres` must be
  added to `SYNCED_PATHS`** (or `LOCAL_ONLY_PATHS` for per-player settings like
  the camera), or it will not be synced, saved as an override, or reset.

### Tuning online

`scripts/networking/tuning_sync.gd` (autoload `TuningSync`) keeps everyone in an
online match on the **host's** tuning. Only the host can edit:

- Every F1 edit, Revert and Reset on the host is sent to all clients (reliable
  RPC, keyed by the tuning file's path and the property name). F2/F3 preset
  switches are sent the same way; clients' F2/F3 do nothing.
- When a client connects, the host sends **every** tuning value it has, not
  just its edits, so a friend on an older build still plays the host's numbers.
- On a client the menu is **view-only**: controls are disabled, host changes
  appear live with "Host set … → …", and the status line says the host owns
  tuning. The **Camera tab stays editable** — it is per-player and never synced.
- When a client leaves the session it goes back to its own shipped values plus
  its own saved overrides.

This matters for more than fairness. Each client simulates its own car from its
local tuning to predict it (see NetMatchSync), so a handling value it never
received would make its prediction disagree with the host and rubber-band.

The host announces preset `-1` when the cars are on the arena's own
`tuning_default.tres` rather than one of the presets, so clients stay on that
same file instead of switching to preset 0.

Camera settings moved out of node exports into a `CameraTuning` Resource for this
reason: node properties cannot be saved without writing the whole scene, and the
camera is exactly what needs tuning. `camera_arena.tres` is the anchored top-down
shot, `camera_chase.tres` the original single-player chase camera.

## Arena

`scripts/arena/circular_arena.gd` builds the round arena in code: a ring of flat
box segments (64 by default), pillars, and a disc floor. Godot has no inside-out
primitive and a concave trimesh is fragile against `CharacterBody3D` sweeps, so
the wall is a polygon. That also suits the arcade glide, which works off one
surface normal per contact — at 64 segments the normal turns 5.6° per joint.

## Ported so far

| Godot | Unreal |
|---|---|
| `scripts/vehicle/arcade_vehicle.gd` | `UArcadeVehicleMovementComponent` — gas, handling, drift, reverse steering, arcade wall glide |
| `scripts/vehicle/vehicle_tuning.gd` | `UCaddyVehicleTuningDataAsset` — Gas, Handling, Collision configs |
| `scripts/vehicle/vehicle_collision_event.gd` | the `Attr.Collision.*` HitRegister attribute payload |
| `scripts/combat/impact_adjudicator.gd` | `UHRN_AdjudicateVehicleCollision` + `UHRN_EmitVehicleCollisionGameplayEvents` |
| `scripts/combat/impact_tuning.gd` | those two nodes' config, plus the gates from `FCaddyVehicleCollisionHitRegisterConfig` |
| `scripts/combat/vehicle_combat.gd` | `UCaddyVehicleAttributeSet`, the damageable component, `UCaddyVehicleKnockbackAbility`, `UCaddyVehicleStaggerAbility` |
| `scripts/combat/combat_tuning.gd` | attribute defaults plus both abilities' tier tables |
| `scripts/combat/impact_tier.gd` | `EHRVehicleCollisionImpactTier` |
| `scripts/vehicle/player_vehicle_driver.gd` | `ACaddyVehiclePawn` input half |
| `scripts/camera/vehicle_camera_rig.gd` | `UCaddyVehicleCameraComponent` + SpringArm rig |
| `scripts/vehicle/vehicle_feel.gd` | `UCaddyVehicleFeelComponent` — engine vibration, squash/stretch, lean, impact pulse |
| `scripts/vehicle/feel_tuning.gd` | `FCaddyVehicleFeelConfig` |
| `scripts/fx/hit_stop.gd` | the feel component's hit stop, rebuilt as the single owner of `Engine.time_scale` |
| `scripts/util/ue_math.gd` | `FMath::FInterpTo` / `VInterpTo` / `FInterpConstantTo` / `InterpEaseInOut` |

## New in the Godot build

No Unreal counterpart; each is described in its own section above.

| Godot | What it is |
|---|---|
| `scripts/combat/vehicle_momentum.gd`, `clash_arbiter.gd` | Momentum contest |
| `scripts/fx/impact_fx.gd`, `impact_vfx.gd`, `drift_trail.gd` | Hit emphasis and drift trails |
| `scripts/input/`, `scripts/ui/join_screen.gd`, `scripts/match/match_manager.gd` | Local multiplayer |
| `scripts/networking/` | Online multiplayer and tuning sync |
| `scripts/debug/tuning_overrides.gd`, `tuning_panel.gd` | Editable, saveable tuning in the debug menu |
| `scripts/arena/circular_arena.gd` | Arena |

## Not ported yet

- The HitRegister pipeline itself. Unreal's node graph, gameplay tags and
  attribute maps are replaced by direct calls: attacker's `ImpactAdjudicator`
  scores the hit, then calls `receive_impact` on the target's `VehicleCombat`.
  Same attacker → target flow, no tag plumbing.
- GAS. No ability system, no gameplay effects, no attribute replication.
- Unreal's replication itself. The Unreal build is server-authoritative with
  client input RPCs; online play here takes the same shape over Steam (see
  Online multiplayer) but is its own implementation, not a port.

## Conversions applied

- **Units**: Unreal cm → Godot m (÷100). Interp speeds and angles are unitless
  and carry over unchanged. Every value in `vehicle_tuning.gd` notes its UE default.
- **Axes**: UE is left-handed, +X forward / +Y right / +Z up. Godot is
  right-handed, −Z forward / +X right / +Y up. `UeMath.heading_to_yaw` and
  `yaw_to_heading` are the only places that convert between a planar direction
  and a yaw — go through them.
- **Interpolation**: Godot's `lerp` is not Unreal's `FInterpTo`. Use `UeMath`,
  or the ported tuning numbers stop meaning what they meant.

## Deliberate differences from the Unreal build

- **Drift is the resting state, expressed directly.** Unreal reached this via
  `bInvertDriftInput = true` computing `Effective = 1 - Raw`, so an unheld button
  meant "drifting". That inversion is gone; the input channel is now `grip_input`
  where 0 is the car's default loose state. The button is a tuning aid for A/B-ing
  the two friction values and is earmarked for another mechanic.
- **`move_intent_dead_zone` is applied to the raw stick**, before normalising.
  In Unreal `ComputeWorldMoveIntent` normalised first, so `SetMoveIntent`'s dead
  zone test could never fire for a player and Enhanced Input's own dead zone did
  the work. Godot's InputMap has a per-action dead zone too (0.2), so the
  structure matches; the field is just no longer dead.
- **Camera yaw is world-fixed at 0**, matching the Unreal boom's
  `SetUsingAbsoluteRotation(true)`. This is load-bearing: move intent is
  camera-relative, so rotating `CameraRig` rotates the control scheme.
- **The brake-dash is gone, replaced by a light attack.** See the section below.
  What follows described the dash while it existed, and is kept because the
  reasoning still explains the shape of what replaced it.
- **One brake-dash state machine, not two.** Unreal ran the same Ready → Braking
  → Charging → Dashing logic in both `UCaddyVehicleSkillComponent::TickComponent`
  and `UCaddyVehicleBrakeDashAbility` on a 120 Hz GAS timer, selected by
  `bUseGASAbilityStateMachine`. There is one copy here, ticked at the physics rate.
- **Skill target lock uses a `ShapeCast3D` plus a group name** in place of GAS
  target actors and `UHitRegisterTargetingProfile`. Same sweep shape and nearest-
  candidate selection; off by default, as in the Unreal config.

- **Knockback cancels an active brake-dash.** Unreal let the dash ability and the
  knockback ability both hold `SetExternalVelocityControlEnabled(true)`, so
  whichever finished first handed control back while the other was still running.
  `VehicleCombat` aborts the skill first, keeping one owner of velocity at a time.
- **Damage is a plain clamped subtraction.** Unreal routed it through an
  `IncomingDamage` meta attribute and `PostGameplayEffectExecute`; without GAS
  that indirection buys nothing.

## Implementation notes

- `_perform_movement` uses `move_and_collide` in an explicit iteration loop, not
  `move_and_slide`. `move_and_slide` runs its own slide resolution and rewrites
  velocity, which would fight the arcade glide response.
- **`_perform_movement` restores the car's height after every move.**
  `move_and_collide` only sweeps in the plane, but its depenetration does not:
  started more than ~0.3 m inside another car, it pushes out vertically by a
  full car height (0.7 m). Online this happened to the client's own car whenever
  a puppet, drawn in the past, was placed inside it. The car sank until only its
  roof showed above the floor, or climbed onto the other car, and stayed there,
  since nothing else writes y. Now a deeply overlapped car passes through
  instead; the host still decides the hit.
- Physics tick order is set by `process_physics_priority`: input driver `-10`,
  skill `-5`, combat `-4`, vehicle `0`. So each frame runs input → skill override
  → knockback override → movement. Reordering these desyncs effects by a frame.
- **Hand-written `.tscn` files must declare node exports in the node header.**
  An `@export var foo: SomeNode` assigned as `foo = NodePath("../Bar")` resolves
  to **null** unless the header also lists it:

  ```
  [node name="Thing" type="Node" parent="." node_paths=PackedStringArray("foo")]
  foo = NodePath("../Bar")
  ```

  The editor writes this automatically; authoring scenes by hand does not. It
  fails silently — every such export was null for a while here, and the scripts
  limped along on their `get_parent()` fallbacks in `_ready`, so nothing errored.
  Resource exports (`ExtResource`) are unaffected.
- **`_ready` is too early to touch sibling nodes.** While it runs the rest of the
  scene is still being built: `add_child` on a sibling fails with "parent node is
  busy setting up children", and node exports have not resolved. `MatchManager`
  defers its spawn with `call_deferred` for exactly this.
- **Keep shared types leaf-level.** GDScript handles cyclic `class_name`
  dependencies badly: two classes referencing each other made the resolver spin
  and eat memory rather than report an error. `ImpactTier` exists as its own
  script for exactly this reason — do not fold the enum back into
  `ImpactAdjudicator`.
