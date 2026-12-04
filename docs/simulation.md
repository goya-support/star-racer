# Simulation

The driving simulation lives in the `sim/` crate. The server runs it with full authority. It sits
in a crate of its own rather than in `server/` so the client can run the exact same code later, to
predict its own car between server updates; nothing in it knows the wire exists (see
[Architecture](architecture.md#workspace-layout)).

## Conventions

- Cars move on a plane: `x` and `y` in meters, speeds in m/s. The relief and the banking of the
  road add a height over that plane, which the car follows but does not simulate in three
  dimensions.
- Angles are radians counter-clockwise from `+x`, so **a positive angle turns left**. Track files
  use degrees with the same sign, because people write them.
- Steering input is the exception: **positive steers right**, like a gamepad stick. The car code
  converts once, in `Car::steer`.
- The simulation advances in fixed ticks of `TICK_SECONDS` (60 per second). A fixed step keeps the
  behavior independent of frame rate and server load, and it is what the client's prediction of
  the player's car rests on (see [Latency](latency.md#prediction)): replaying the same inputs
  must produce the same result.

## The car model

The model is arcade on purpose. The goal is a car that feels precise and readable with a gamepad,
not a car that behaves like a real one.

The one structural choice is that **velocity and heading are separate**. Every tick:

1. **Steering** first turns the wheel, `Car::steering`, toward the stick: every tick it closes a
   share of the gap, `steering_rate` per second. It moves on the very tick the stick does, so
   there is no delay before the car turns, and it eases in as it gets there: the car turns gently
   at first and a little harder as the wheel comes round, whether the stick is flicked or a key
   pressed. The wheel, not the stick, sets a target yaw rate: `speed / turning radius`, scaled by
   it. The turning radius grows with speed, from `turn_radius_slow` to `turn_radius_fast`, so full
   lock stays controllable at speed. The yaw rate goes straight for that target, held back only
   by the car's weight (step 2); until v0.1.57 a `steering_response` smoothed it first, which
   measured made no difference the weight did not already make. The car always steers at
   least as if it went `min_steering_speed`: there is no reverse, so this is what lets a car stopped
   against a wall turn away from it.
2. **The car's weight** then holds the rotation back: it changes by no more than
   `yaw_acceleration` per second, gathering steadily and dying away the same way when the stick
   lets go (see [Weight](#weight)).
3. **The velocity is split** along the new heading. The part along the heading is driven by
   accelerating or coasting. The sideways part, whatever the rotation left behind, decays at
   the rate set by `grip`.
4. **Walls** push the car back and absorb the speed going into them.

Because the sideways part decays instead of vanishing, the car slides a little in turns, though
since v0.1.44 the grip is high enough that the travel stays close to where the car points. What
the player sees of a hard turn is the nose unscrewing, the body (`Car::body`) swung off the
travel and drawn, which moves the car nowhere; **drift** builds on that unscrewing (see
[Unscrewing, not carried out](#unscrewing-not-carried-out)).

### Weight

The car is heavy since v0.1.14, at the user's request ("add some heaviness to the gameplay"),
in all four of the ways they were offered: momentum, weight in the turns, a heavier wheel, and
weight that shows. The first three are the simulation's, and every one of them is a number in
`car.ron`; the last is the client's, the body on springs and the camera that feels them (see
[Architecture](architecture.md#displaying-the-race)).

- **A heavier wheel.** `yaw_acceleration`, 250 degrees per second per second, caps how quickly the
  rotation changes. It still starts on the very tick the stick moves, which is what the user asked
  for on 2026-09-28, but it gathers steadily rather than at once, and dies away steadily once the
  stick lets go, so the car carries on round a little. Small corrections never meet it: half lock
  at top speed turns the car at 12 degrees per second after 50 ms and 25 after 100 ms, against 15
  and 26 before. Full lock does, 12 and 25 against 30 and 51, and a slalom does, the rotation
  taking about 0.6 s to swing from one side to the other. `steering_rate`, the wheel itself, stays
  at the 14 the user had settled on: lowered to 10 or 8 as well, it made the car one the autopilot
  could no longer drift cleanly from information six ticks old. Since v0.1.44 it is 200 (see
  [Unscrewing, not carried out](#unscrewing-not-carried-out)).
- **Weight in the turns.** `grip` is down from 10 to 6, so the travel trails the nose by a sixth
  of a second rather than a tenth: the car is carried further to the outside before it follows its
  nose, half lock puts the nose 6 degrees off the travel instead of 3, and a turn let go of carries
  the travel on 11 degrees instead of 8. A drift is not affected: it goes where the stick says, as
  the user wanted it in v0.1.13. Breaking away by turning hard moved with the grip, from 5 degrees
  to 9, so full lock at speed still breaks away and half lock still does not. Since v0.1.32
  the grip is 9 and the angle 7: the user found the car carried out too far and too fast (see
  [Less carried out](#less-carried-out)), and since v0.1.44 the grip is 30, the car going where it
  points, and a drift starts from the nose unscrewing past 11 degrees rather than from the slide.

- **Momentum.** The car takes its time getting up to speed, `acceleration` down from 22 to 16:
  0 to 30 m/s in 3.5 s instead of 2.5, and to 95% of top speed in 7.5 s instead of 5.4 (the same
  7.5 s since, `acceleration` following `top_speed` up to 23.2 for 58 m/s). Above top
  speed it keeps its momentum, and a wall costs more (see [Accelerating](#accelerating-no-brake)
  and [Walls](#walls)).

### Drift

Drift is the heart of the gameplay, in the spirit of Rocket Racing, and the model is drawn from a
recording of it: the car snaps sideways in a third of a second, holds 45 to 55 degrees across its
travel all through the turn, keeps its line and its speed, and pays a boost when it straightens.
The player taps the drift button to go into a drift and lets go of it at once; holding it is only
for tightening a turn further.

That is two things kept apart. **Where the car goes** is set by the stick: in a drift, the stick
turns the travel itself, on a curve of its own. **Where the body points** is the drift angle,
`Car::body`, which swings far across the travel and back: it is drawn, and it decides when a drift
ends, but it never carries the car anywhere. A slide that moved the car would run it wide of every
corner by as far as its travel lags its nose; this one does not.

- **Starting.** Above 12 m/s (`DRIFT_MIN_SPEED`), a press of the drift button with the stick turned at
  least a fifth of the way throws the car into a drift toward the stick, on the tick it is pressed.
  A press is a press: a button held down since before starts nothing. It is remembered for
  `drift_press_buffer`, 0.25 s since v0.1.35 (0.15 before): a thumb often lands on the button a
  moment before the stick has left the center, or before the car is fast enough, and that press
  used to start nothing, with nothing to say why. A drift thrown that way turns in with a kick
  and pivots the body round at once (see [Thrown into a drift](#thrown-into-a-drift-with-a-kick)
  and [A pivot](#a-pivot-not-a-sharper-turn)). Turning hard enough starts one too, without the
  button: while the car grips, its nose unscrews into the turn (`grip_swing_angle`), and the body
  going past `drift_entry_angle` while still asked beyond it breaks the car away toward the side
  it came round. With the shipped tuning, 11 degrees: at top speed full lock and three quarters
  lock break away after 0.37 s, six tenths holds at 9 degrees and half lock at 8 (see
  [Unscrewing, not carried out](#unscrewing-not-carried-out); until v0.1.44 it was the real slide,
  `Car::slip`, that had to pass the angle).
- **The angle.** The body swings toward `drift_angle` times `1 - (1 - s)²`, where `s` is how far
  the steering points into the drift: most of the angle with the first half of the steering, all
  of it at full lock, none with the steering centered or against the drift. The curve eases in
  from the center, where a square root, tried first, swung the body on every twitch of the stick.
  The body **unscrews**: its swing gathers speed at `drift_swing_acceleration` and no faster, up to
  `drift_swing_rate`, and slows down the same way to stop on its angle, so it comes off the travel
  on the very tick the drift starts, slowly, then faster and faster, and never lunges, whether the
  drift starts, the stick eases or the drift ends. It brakes on a curve that allows for the tick,
  so it lands on its angle instead of hunting around it. With the shipped 55 degrees, 400 degrees
  per second per second and 140 per second (since v0.1.55, see [A pivot](#a-pivot-not-a-sharper-turn)),
  a drift broken into at full lock without the button has the body 37 degrees across a quarter of
  a second after it breaks away and all 55 at half a second; a drift thrown with the button starts
  its swing at `drift_kick_swing` instead, 25 degrees at 0.15 s, 44 at 0.3 s and 55 at 0.5 s. With
  36, 150 and 45 (v0.1.35 and v0.1.36), a tap at full lock had the body 6 degrees across after a
  quarter of a second, 17 after half a second, 28 after three quarters and all 36 at 1 s. From
  v0.1.37 to v0.1.56 the swing had a **knee** (see [Faster still](#faster-still-and-a-knee)), gone
  since it stopped changing anything (see [Fewer drift numbers](#fewer-drift-numbers)). When a drift
  starts, the body takes over whatever slide the car had and the heading becomes the travel, so
  nothing on screen jumps.
- **Turning.** The stick sets a **signed curvature**: fully to one side turns on
  `drift_radius_tight`, centered runs straight, whichever side the drift is on. That is the curve
  of a drift under way: from the press, the curve tightens from the gripping car's to it as the
  body swings out, so a drift turns harder as it gets going rather than all at once, and a car
  breaking away by turning hard carries on on the curve it was gripping on. The curve follows the
  wheel through the car's weight alone, as gripping does, and the travel keeps all of its speed as it
  turns.
- **Speed.** A drift costs nothing: without the button, the car keeps its speed however long it
  drifts, as in the recording.
- **The button.** Never needed after the press, and holding it does three things. It multiplies
  the drift radius by `drift_button_tighten`, pulling the turn tighter than the stick alone can,
  more and more from the press until it has been held 0.4 s (`DRIFT_BUTTON_TIGHTEN_TIME`): the tap of a
  thumb that starts a drift, a tenth of a second or so, barely tightens it, where it used to pull
  the turn 40% tighter for as long as the tap lasted and let it go again. It
  keeps the drift alive when the body comes back into line, so a drift can be carried down a
  straight; and with the stick more than half way against the drift, it carries the drift over to
  the other side, charge and all, so an S is one drift, the body swinging twice its angle across
  in about 1.2 s. And since v0.1.78 it is how a drift is made to pay
  (see [A held drift pays](#a-held-drift-pays)): it charges `drift_button_charge` (1.7) times
  faster, the body swings out only to `drift_button_angle` (0.65) of its angle once held, and it
  costs nothing but `drift_button_drag_ramp` (0.25 m/s² more for every second held).
- **Charging.** The drift builds a charge: seconds of drift, counted from half to one and a half
  times real time as the stick goes from centered to fully into the drift. Steering out of the
  drift charges at the slow end, never backwards.
- **Ending.** The body back within 8 degrees (`DRIFT_EXIT_ANGLE`) of the travel, with the stick keeping it
  there, centered or against the drift, ends the drift and pays out, unless the button is held.
  With the shipped tuning, a drift ends 0.47 s after the stick straightens, as the steering
  unwinds and the body swings back into line (0.6 s before v0.1.35, then 0.8 s while the body
  swung back slowly, until the faster swing of v0.1.55). Falling
  below `DRIFT_MIN_SPEED` ends it and pays out too.
- **Boost.** Ending the drift converts the charge beyond `drift_min_charge` into
  `drift_boost_rate` seconds of boost per second, up to `drift_max_boost`: with the shipped tuning,
  the full 1.2 s of boost takes 2.7 s of charge: 1.8 s of drift at full lock, up to 5.4 s with
  the stick barely into it. A boost raises the top
  speed to `boost_top_speed` and pushes at `boost_acceleration`, in full up to `top_speed` and
  fading out above it, even without the accelerator. After it, the car keeps its momentum: what
  is left above `top_speed` fades at `overspeed_drag` (see
  [Accelerating](#accelerating-no-brake)). The boost was raised on 2026-11-11 at the user's
  request ("Increase the boost out of a drift"): to 52 m/s from 48, three tenths above `top_speed`
  where the recording's fifth had been kept, pushing at 45 m/s² instead of 35, for up to 1.2 s
  instead of 1, and charged a quarter faster. What a full boost adds over top speed went from 8
  to 12 m/s, and the skyway's drifting lap from 45.9 to 44.4 s before any turbo. At 54 m/s the
  autopilot was still clean from live state but spent a second against the walls when six ticks
  late, so 52 is where it stopped. Since v0.1.37 it is 75 m/s at 65 m/s² (58 at 50 in v0.1.35), still three tenths
  above a `top_speed` raised to 58.
- **Losing it.** A drift that hits a wall ends at once and pays nothing. The body settles back
  into line on its own, and the button, still held, starts nothing until it is pressed again. A
  graze is forgiven: meeting the wall at less than 3 m/s into it (`DRIFT_WALL_TOLERANCE`), keeps
  the drift, though it charges nothing on the ticks it touches. The tail of a car swung 55 degrees
  (36 from v0.1.35 to v0.1.54) across the road brushes a wall often, and losing two seconds of
  charge to it was a punishment
  out of proportion.

The car state carries all of it (`slip`, `body`, `drift`, `drift_charge`, `drift_held`,
`drift_button`, `drift_press`, `boost`), so the simulation stays one deterministic step, and the client predicts
a drift exactly as it predicts the rest.

The tuning stays on the server, so the snapshots carry two gauges the server works out for the HUD:
the boost that ending the drift now would give, and the boost left, both as shares of
`drift_max_boost`. Since v0.1.78 the HUD's DRIFT arc reads the charge itself from the predicted
car and the tuning, from nothing to the most a drift pays, with a notch where it starts to pay
(see [Interface](ui.md#screens)); until then a second arc of green segments was drawn on the road
around the back of the car, as Rocket Racing draws it, folded into the HUD's at the user's word.

### Turbo

Drifting fills a second thing, as in Rocket Racing: the **turbo meter**, three charges
(`TURBO_CHARGES`), which a press of the turbo button spends one at a time (2026-11-11, the user's
request "Add a turbo bar").

- **Filling.** Every second of drift charge fills `turbo_fill` charges, 0.2 with the shipped
  tuning: a charge of turbo for five seconds of charge, which a drift at full lock builds in 3.3 s
  and one barely steered in 10. It fills as the drift goes, not when it ends, so the meter is seen
  to move, and a drift lost to a wall keeps what it had filled. The skyway's ten drifts fill a
  little over two charges a lap.
- **Firing.** A press with at least one whole charge spends it on `turbo_seconds` of boost, 2 s,
  toward `turbo_top_speed`, 87 m/s (67 in v0.1.35, 60 before), half as much again as `top_speed`,
  pushing at `turbo_acceleration`, 80 m/s² (62, 55), in full up to `top_speed` and fading out toward its own top speed
  as a boost's does. A press is a press: holding the button fires once. A press while a charge is
  firing does nothing and spends nothing, and so does one with less than a whole charge.
- **With a boost.** The turbo is the stronger of the two and takes over while it fires; a drift's
  boost running under it runs out unused. Drifting through a turbo is allowed, and fills the
  meter again.
- **After it.** The car keeps its momentum as after any boost, the excess over `top_speed` fading
  at `overspeed_drag`.

The meter starts every race empty, the cars being put back on the grid. It is carried in the car
(`turbo`, `turbo_boost`, `turbo_button`), so the client predicts a turbo as it predicts a drift,
and a snapshot adds the gauge of what is left of the charge being fired. The HUD draws the meter
as an arc of three stretches under the car (see [Interface](ui.md)).

To be judged by the user: how quickly it fills, what a charge is worth, and whether a wall should
cost some of it.

#### How the drift got here

Four models came before this one, and each taught something.

1. **v0.1.12.** The button, held with the stick turned, locked a side, and the travel caught up with
   the nose at `drift_grip` 3.5. That real lag carried the car about `speed / drift_grip`, some
   11 m at 40 m/s, before it turned at all: the drift felt thrown to the outside of every corner.
2. **v0.1.13 to v0.1.18.** The slide became a drawing: the path followed the heading closely and a
   separate angle, 20 to 45 degrees, showed a slide that never moved the car. The button said when
   the drift was on, since the car never came off its axis.
3. **2026-09-20.** The drift was to start by going off the axis and end by coming back into it,
   the button no longer needed, so the angle had to become real, at `drift_grip` 4. It settled at
   20 degrees, 26 with the button held, a second to get there, and the travel a quarter of a second
   behind the nose ran the car several car widths wide: why `serpentine` went and the roads grew to
   28 m. The drift also dragged, harder the longer it lasted.
4. **2026-09-27.** A recording of Rocket Racing showed what the drift is meant to be: twice the
   angle, at once, on the line, with no speed lost, and the button only tapped. A real angle that
   large would run the car tens of meters wide, so the angle is a drawing again; but it is the
   drawing that decides, which keeps the rule of 2026-09-20: off the axis starts a drift, back into
   line ends it, and the button held keeps it. The cost moved from the drift to the button, since
   the recording drifts for seconds at top speed without holding anything.
5. **2026-09-28.** Much better, the user said, but the steering had to be smoother. It jerked: the
   stick went straight into the yaw rate and the body followed its target at a plain rate, so the
   nose's rotation jumped by 479 degrees per second on the tick a drift began, turned back on
   itself when the stick eased from full lock to half, and jumped by 382 the other way when the
   stick straightened. The wheel now turns toward the stick at `steering_rate` and the body swings
   like a spring, and the rotation never changes by much more than 40 degrees per second from one
   tick to the next. The price is a slower swing: 45 degrees after about 0.4 s rather than 0.25,
   and a drift that ends half a second after the stick straightens rather than a quarter.
6. **2026-09-28, later.** There was a small delay before the car turned, the user said, which had
   to go: it should deviate gently at once, then a little more. The wheel of the step before
   turned at a fixed rate from where it stood, and the yaw rate followed it through a lag of its
   own, two delays in a row: half lock turned the car at 3% of its eventual rate on the first
   tick and 17% after 50 ms. The wheel now closes a share of its gap every tick, so it moves most
   on the very tick the stick does and eases in as it arrives, and the yaw rate follows it almost
   at once: 14% on the first tick, 42% after 50 ms and 72% after 100 ms, much as before the wheel
   existed, but still with no jump from one tick to the next.
7. **2026-10-03.** When steering, the user said, the drift waited a little, then turned too hard:
   rather than resisting, it should unscrew at once, slowly, then more and more. Traced tick by
   tick, the spring of the step before pulled hardest at the start, so the body barely moved for
   a few ticks and then lunged: tapped at full lock with a press of a tenth of a second, the
   nose's rotation peaked at 288 degrees per second after 0.12 s and fell back under 100, the tap
   itself pulling the turn 40% tighter while it lasted. Broken into by turning hard, the car
   gripped for a quarter of a second, then the drift's tighter curve and the spring came in on
   the same tick, the rotation jumping by 93 degrees per second. The body's swing now gathers
   speed at a steady rate, up to a fastest swing; the curve tightens from the gripping car's to
   the drift's as the body swings out; and the button's tightening comes in over 0.4 s of
   holding. The nose now turns at 53 degrees per second after 50 ms, 150 after 0.18 s and at most
   192, from a quarter of a second to half a second, changing by no more than about 18 degrees per
   second from one tick to the next, whether the drift is tapped into or broken into. The price is
   a swing of three quarters of a second rather than 0.4, and an S carried through on the button
   in 1.2 s rather than half a second.

Measured at full lock from top speed on an open road, with the shipped tuning, tapping the button
for a tenth of a second:

| | 2026-09-20 | 2026-09-28 | 2026-10-03 to v0.1.31 | Rocket Racing, recorded |
| --- | --- | --- | --- | --- |
| Into a drift | after 0.27 s of full lock | on the press | on the press | on the press |
| Angle | 20 degrees, 26 held, after a second | 37 degrees at 0.25 s, 52 at 0.5 s | 1 degree at 50 ms, 15 at 0.25 s, 44 at 0.5 s, 55 at 0.75 s | 45 to 55, at 0.35 s |
| The nose's turn after 50 ms and 100 ms | | | 35 and 70 degrees per second, 53 and 96 before the car had weight | |
| The nose's fastest turn | | 288 degrees per second, at 0.12 s | 193, from 0.25 s to 0.5 s | |
| Speed after 2 s | 5% lost, 9% held | none, 6% held | none, 7% held | none |
| Back into line | 0.65 s after straightening | 0.5 s | 0.55 s | about 0.2 s |
| Boost | to 52 m/s, 30% over | to 48 m/s, 20% over | to 48 m/s, 20% over | 21% over |

Since v0.1.32 the angle is 42 degrees and slower to come: 9 at 0.25 s, 27 at 0.5 s, 41 at 0.75 s
(see [Less carried out](#less-carried-out)), and since v0.1.55 it is 55 again, swung much faster (see
[Drift](#drift)).

#### Less carried out

On 2026-11-11 the user found that the car "déporte trop et trop vite quand on drift et/ou
tourne", carried out too far and too fast, and asked to refine it, heavier still if need be
(v0.1.32). Measured first, with a scratch tool outside the repository that steps the shipped car
from top speed on an open road and laps the skyway, two things carried it out, and the weight was
not one of them:

- **Gripping, the travel trailed the nose too far.** At `grip` 6, three quarters lock ran the
  travel 8.4 degrees off the nose, half lock 5.7: the car went wide of where it pointed. Full lock
  took the slide past `drift_entry_angle` (9) in 0.45 s, and the car broke into a drift.
- **Drifting, the body was thrown across.** The chase camera looks along the travel and the car is
  drawn along its body, so the body swinging out is what the player sees as the car being carried
  sideways: 15 degrees at 0.25 s, 43 at 0.5 s, 55 at 0.75 s, at up to 110 degrees per second.

The path of a drift was not wide: it follows the stick, as it has since v0.1.3.

| At top speed | Before | v0.1.32 |
| --- | --- | --- |
| Travel off the nose, half lock, after 1 s | 5.7 degrees | 3.7 |
| Travel off the nose, three quarters lock, after 1 s | 8.4 degrees | 5.5 |
| Full lock without the button breaks into a drift | after 0.45 s | after 0.52 s |
| Body across the travel, a tap at full lock, at 0.25, 0.5, 0.75 s | 15, 43, 55 degrees | 9, 27, 41 |
| The body's fastest swing | 110 degrees per second | 75 |
| Skyway, gripping, live and six ticks late | 52.6 s, 52.8 s, clean | 51.1 s, 51.3 s, clean |
| Skyway, drifting, live | 41.5 s, clean | 41.3 s, clean |
| Skyway, drifting, six ticks late | 45.1 s, 35 ticks against a wall | 43.2 s, 3 ticks |

The numbers: `grip` 6 to 9, `drift_entry_angle` 9 to 7 so that full lock still breaks away (the
user's rule of 2026-09-20) and three quarters lock still does not, `drift_angle` 55 to 42,
`drift_swing_acceleration` 450 to 260 and `drift_swing_rate` 110 to 75. Tried and left: more
weight in the rotation, `yaw_acceleration` 250 to 225 or 200, barely changed the carry (half a
degree) and made the late autopilot scrape 40 to 136 ticks; `grip` 10 kept full lock from ever
breaking away. The rotation itself is unchanged: full lock still turns the drifting car at about
87 degrees per second, and holding the button at 121. All of it is in `car.ron` and reloads while
driving.

#### Faster, and into a slide more easily

On 2026-11-12 the user asked for three things (v0.1.35): the pods faster by default, the car
carried sideways less fast once it is in a slide, and a slide easier to get into. Measured with a
scratch tool outside the repository, as for v0.1.32, stepping the shipped car from top speed on an
open road and lapping the skyway:

| | v0.1.32 to v0.1.34 | v0.1.35 |
| --- | --- | --- |
| Top speed | 40 m/s, 144 km/h | 45 m/s, 162 km/h |
| 0 to 30 m/s, and to 95% of top speed | 3.5 s, 7.5 s | 2.75 s, 7.5 s |
| Full lock without the button breaks into a drift | after 0.52 s | after 0.32 s |
| Three quarters lock without the button | never | after 0.35 s |
| Body across the travel, a tap at full lock, at 0.25, 0.5, 0.75, 1 s | 10, 29, 41, 42 degrees | 6, 17, 28, 36 |
| The body's fastest swing | 75 degrees per second | 45 |
| A drift ends after the stick straightens | 0.6 s | 0.8 s |
| Skyway, gripping, live and six ticks late | 51.1 s, 51.3 s, clean | 45.3 s, 45.6 s, clean |
| Skyway, drifting, live | 41.3 s, clean | 36.6 s, clean |
| Skyway, drifting, six ticks late | 43.2 s, 3 ticks against a wall | 42.3 s, 3 ticks |

- **Faster.** `top_speed` 40 to 45, and `acceleration` 16 to 18 with it: the acceleration fades
  out toward top speed, so their ratio is how heavy the car feels, and it is kept, the car taking
  as long as before to reach its top speed, just a higher one. Boost and turbo follow at the same
  shares of it: `boost_top_speed` 52 to 58 (`boost_acceleration` 45 to 50), `turbo_top_speed` 60 to
  67 (`turbo_acceleration` 55 to 62). The turning radii stay, so the car turns as tightly in
  meters and faster in degrees per second: the drifting car at full lock at 99 degrees per second
  instead of 87.
- **Carried sideways less fast.** As in v0.1.32, what is seen as the car being carried sideways is
  the body swinging across the travel the chase camera looks along: `drift_swing_acceleration`
  260 to 150 and `drift_swing_rate` 75 to 45, and `drift_angle` 42 to 36, so that at the higher
  speed the car slides across its own body no faster than before (26 m/s at full swing, against
  27). The price is the end of a drift, the body swinging back as slowly: 0.8 s after the stick
  straightens instead of 0.6. A `drift_exit_angle` of 10 or 12 to win it back made the autopilot
  six ticks late scrape the walls for 46 to 86 ticks, so it stays at 8.
- **Into a slide more easily.** `drift_entry_angle` 7 to 5, so three quarters lock breaks away as
  well as full lock, and sooner; the higher speed adds to it, a car sliding further off its nose
  the faster it turns. `drift_press_buffer` 0.15 to 0.25 s, so a press of the button made a
  little earlier still counts, and `drift_min_speed` 15 to 12, so a car slowed by a wall can slide
  again sooner. The autopilot that never touches the button now breaks away once a lap on the
  skyway, for about 1.3 s.

#### Faster still, and a knee

The same day the user asked for the game faster again, picking 30% from the choices offered, and
for the car to be carried across "less directly past a certain angle" of steering or drift
(v0.1.37). Measured with the same scratch tool:

- **30% faster.** `top_speed` 45 to 58 m/s (209 km/h), `acceleration` 18 to 23.2 (the same 7.5 s
  to 95% of it, 0 to 30 m/s in 1.8 s), boost 75 m/s at 65 m/s², turbo 87 m/s at 80 m/s². Alone,
  that broke the car: sliding grows with speed, so half lock broke into a drift, and the
  autopilot six ticks late spent 34 ticks against the walls gripping and 259 drifting. Three
  numbers bring the slide back to what it was at 45 m/s: `grip` 9 to 11.6 (the same 9 × 58 / 45),
  `turn_radius_fast` 32 to 38 and `drift_radius_tight` 26 to 30 m, the car turning a little wider
  in meters and faster in degrees per second than before (full lock at top speed 87 degrees per
  second gripping, against 81). Full lock breaks away at 0.35 s, three quarters lock at 0.52 s.
  `drift_entry_angle` 4.5, to keep three quarters lock at 0.37 s, made the late autopilot scrape
  in both styles, so it stays at 5.
- **The knee.** Two new numbers, `drift_swing_knee` and `drift_swing_knee_rate` (see
  [Drift](#drift)): the slide comes as directly as before up to 15 degrees across, then grows at
  half the rate. At 18 degrees and 0.4 it held back about as much and the late autopilot scraped
  more; at 15 and 0.5 the drifting autopilot six ticks late improved (97 ticks against a wall
  instead of 134 without the knee). The body still reaches its full 36 degrees, a quarter of a
  second later.

| At 58 m/s | No knee, `grip` 9, radii 32 and 26 | Shipped |
| --- | --- | --- |
| Half lock without the button | breaks away at 0.45 s | never |
| Body across, a tap at full lock, at 0.5, 0.75, 1 s | 17, 28, 36 degrees | 17, 23, 29 |
| Skyway, gripping, live and six ticks late | 30.3 s clean, 45.0 s with 34 ticks | 36.5 s, 36.2 s, clean |
| Skyway, drifting, live | 29.4 s, clean | 29.4 s, clean |
| Skyway, drifting, six ticks late | 65.0 s, 259 ticks | 41.5 s, 97 ticks |

The drifting autopilot six ticks late is what a client's `--autopilot-drift` drives, and at this
speed it scrapes: unattended checks on the client still finish their laps, but the clean lap a
client has is the gripping one. The server's autopilot, which drives a finished car, sees the car
live and is clean.

#### Unscrewing, not carried out

On 2026-11-13 the user asked for a big pass on the handling (v0.1.44, protocol 29): "je veux + de
lourdeur, de devissement plus que de déportement". Until then a gripping car showed a hard turn
one way only: its travel trailed its nose (`Car::slip`), which is the car being carried wide, and
that same slide passing `drift_entry_angle` was what broke it into a drift. Carrying the car out
was how it unscrewed.

Now the two are apart while gripping, as they have been in a drift since v0.1.3:

- **The nose unscrews, drawn and not driven.** While the car grips, the body swings off the
  travel, tail out, toward `grip_swing_angle` (16 degrees) times the share its sideways
  acceleration is of full lock's at top speed, with the same swing as a drift's: gathering speed at
  `drift_swing_acceleration`, never lunging. It moves the car nowhere.
- **The travel stays where the car points.** `grip` 11.6 to 30: the travel trails the nose by 1.1
  degrees at half lock where it trailed 3.4.
- **Breaking away is the nose going too far.** A drift starts without the button when the body is
  past `drift_entry_angle` (11 degrees) and still asked beyond it, on the same side, so a body
  left across by a wall or a drift just ended starts nothing. Half lock unscrews 8 degrees and
  holds; three quarters lock breaks away after 0.53 s, full lock after 0.47 s. The drift carries on
  from the angle the nose already had.
- **Weight.** `yaw_acceleration` 250 to 200, the rotation a quarter slower to gather and to die;
  `drift_swing_acceleration` 150 to 120, the unscrewing gathering more slowly (a tap at full lock:
  5, 15, 23 and 28 degrees at 0.25, 0.5, 0.75 and 1 s); `overspeed_drag` 0.5 to 0.35, a boost
  lingering longer. On the client, the body rolls slower and further (1 Hz and 9 degrees, from 1.3
  and 6), pitches slower, and the chase camera swings back behind the car a little later
  (`HEADING_FOLLOW` 5), which shows the nose coming round.

The autopilot could not drive it as it was: it steered at where the nose points, and a rotation
that gathers and dies slowly took it past its line and back. It now aims from where the rotation
under way will have taken the nose 0.2 s later (`YAW_LEAD`). That alone is worth more than the
weight costs:

| Skyway, neutral autopilot | v0.1.43 | v0.1.44 |
| --- | --- | --- |
| Gripping, live and six ticks late | 36.5 s, 36.2 s, clean | 30.5 s, 30.5 s, clean |
| Drifting, live | 29.2 s, clean | 29.1 s, clean |
| Drifting, six ticks late | 41.5 s, 97 ticks against a wall | 33.9 s, 12 ticks |

The gripping lap is six seconds faster because the autopilot now breaks away seven times a lap at
full lock, and takes its boosts; drifting with the button still wins. Tried and left:
`yaw_acceleration` 185 or 170, which put the drifting lap on the walls (5 to 151 ticks), and
`steering_rate` 12 or 11, which did the same to the late one (16 to 65).

#### What drifting is worth

Measured with the shipped tuning, the autopilot lapping each circuit twice: once never touching the
drift button, once tapping it into the turns. The rows below the skyway were measured with the
models of their time.

| Track | Without the button | With it |
| --- | --- | --- |
| **skyway** (34 m, relief from 3 to 47 m) | 36.5 s | **29.4 s** |
| skyway, at 45 m/s (v0.1.35 and v0.1.36) | 45.3 s | 36.6 s |
| skyway, at 40 m/s (v0.1.32 to v0.1.34) | 51.1 s | 41.3 s |
| skyway, before the handling was carried out less (v0.1.31) | 52.6 s | 41.5 s |
| skyway, the same without firing the turbo | 52.6 s | 44.4 s |
| skyway, before the bigger boost and the turbo (v0.1.22) | 52.6 s | 45.9 s |
| skyway, before the car had weight (v0.1.13) | 49.9 s | 45.9 s |
| skyway, with the drift of 2026-09-20 | 49.9 s | 46.9 s |
| esplanade (28 m, bottlenecks of 13 to 15 m), no longer shipped | 41.5 s | 39.2 s |
| esplanade, as it was before v0.1.16 | 48.4 s | 46.6 s |
| four-corners (16 m), no longer shipped | 18.2 s | 17.2 s |
| hippodrome (16 m), no longer shipped | 14.9 s | 14.8 s |

The hippodrome was the thin margin, and it should have been: its turns were 38 m sweepers taken
nearly flat, where tightening the line buys little and the drag costs real speed. The skyway is the
opposite, slaloms and bowls with hardly a straight, and drifting is worth 11.1 s a lap on it, 21%,
the most of any circuit so far: ten drifts, 22 s of the 41.5 spent sliding, a boost out of every
one, and two charges of turbo fired on the way, worth 2.9 s between them (at 45 m/s since v0.1.35,
8.7 s, 19%, three charges fired). Without the button, the autopilot never turned hard enough on it
to break away until v0.1.35, and now does once a lap. The car's
weight (v0.1.14) widened the gap from 3.9 s: the gripping lap lost 2.7 s, to the slower start, the
heavier wheel and the looser grip, while the drifting lap lost nothing, its boosts now lingering
where they used to be gone in two seconds.

The rule `shipped_tracks_are_drivable` enforces is what holds whatever the table says: on every
shipped circuit the drifting lap must be the faster one, and a tuning or a road where holding the
button stops paying fails CI.

### The jump

Since v0.1.48 (protocol 30), the user's request "Rajoute le saut, qui fait faire un léger saut à
la voiture si on appuie une fois, et si on maintient on a un vrai thruster, comme dans Rocket
Racing": a press of the jump button lifts the car off the road; held, it becomes a thruster.

The car has an `altitude` over the road and a `climb`, its speed up from it (`Car::fly`). On the
road, a press sets the climb to `jump_speed` (6 m/s); in the air `air_gravity` (28 m/s², nearly
three times the road's, so a hop is short and snappy) pulls it back: **a tap hops 0.64 m for
0.43 s** (1 m for 0.4 s since v0.1.50, see [Snappier](#snappier); the figures here are those of
v0.1.48). Held past `thrust_delay` (0.15 s, so a tap never touches it), the **thruster** pushes up
at `thrust_acceleration` (46 m/s²), less and less as the car nears `thrust_ceiling` (8 m): the
push and the pull meet about 3 m up, where the car hovers. It burns a tank of `thrust_seconds`
(1.5 s), filled again only on the road at `thrust_recharge` (0.75 s a second, two seconds empty to
full); with the tank empty the car falls, about 2.1 s after it left the road. Letting go in the
air ends the thrust for that jump: holding the button again before landing does nothing.

The jump changes only the height: the car keeps its speed, its heading and its steering in the
air. Until v0.1.49 the walls held it at any altitude; since v0.1.50 they hold it only as high as
they stand (see [Off the road](#off-the-road)). In the air it feels no slope, so a jump off a crest carries its speed instead of losing
it to the climb, and it touches no speed pad: jumping a pad misses it, which a test checks. It
lands softly, the climb set to nothing on the road. Everything is in the car, so it is predicted
and reconciled like the rest; the server checks that `jump_speed`, `air_gravity` and
`thrust_ceiling` are positive.

On screen the car rises by its altitude along the road's own up while its shadow and the light
under it stay on the road, shrinking with the height (`stay_on_the_road` in `race.rs`); a flame
points down from under the hull while the thruster burns; the chase camera rises 0.7 of the
height with the car, so the car is seen lifting off; and the HUD shows the tank as its THRUST arc,
lit while the car is in the air or the tank is filling. What the jump is for, the rift says
(v0.1.49): its road is missing in four places (see [Tracks](tracks.md#gaps)).

### Hop, then thrust

In v0.1.52, the user's word "Améliore le feeling du saut. Il faut que ça saute puis thrust.
D'ailleurs fais en deux touches bindable, mais mis sur le même bouton par défaut, qui d'ailleurs
est Croix/A. Agrandis les précipices, car on doit pouvoir thrust bien davantage. [...] On doit
pouvoir drift, maintenir le s'envoler en conservant la barre de drift pour la relâcher plus tard."

**Two inputs.** `CarInput::jump`, pressed on the road, hops; `CarInput::thrust`, held in the air,
fires the thruster. They are two actions to bind, on the same keys and button by default (Space,
Q and A / cross; see [Interface](ui.md#settings)), so a press hops and a hold flies, and either
can be moved apart from the other. The thrust alone on the road did nothing until v0.1.78; now a
press of it alone lifts the car on the thruster at once, with neither the hop nor the ignition's
kick (the user's word: "Activer le Star Fly seul doit faire monter/voler quand meme, juste il n'y
a pas de jump/bump"). On a gamepad the two are apart by default (circle and cross), so this is
what cross alone does. It takes a new press: held through a landing, the thrust does not lift the
car again (`Car::thrust_button`).

**Two stages.** The thruster lights only once the hop has had `thrust_delay` (0.2 s), which is
the top of the hop with the shipped car: the car pops 0.9 m up, hangs there for an instant, then
the thruster lights with a **kick**, its climb brought up to `thrust_kick` (7 m/s) on that tick,
once a flight (`Car::ignited`), so it is felt as a second push rather than the hop going on. It
then climbs at 7 m/s, rises to 5.4 m and settles at 5 m, `thrust_damping` (4 per second) holding back
its climb so it does not bob round its hover; the same damping catches a car that lights its
thruster while falling. Unlike before, a thrust let go and pressed again in the air lights the
thruster again while the tank lasts. The tank holds `thrust_seconds` 3.5 s (1.5 before), filled
on the road at `thrust_recharge` 1.4 s a second: a full flight, the thrust held from the press,
is 4.2 s in the air and about 240 m at top speed (110 before). `thrust_acceleration` is 100 m/s² and `thrust_ceiling` 10 m.
On the client the hop pops, the ignition thumps and roars, the burn has a roar of its own in the
drone, landing knocks, and a gamepad rumbles at each.

**A drift is held through the air**, as in Rocket Racing. A car that leaves the road drifting
stays drifting until it lands: nothing ends the drift in the air, its charge neither grows nor
pays out, holding the button brakes nothing, and no new drift starts there. On the road again it
carries on, and ends as any drift does, paying its boost when the stick lets it come back into
line. So a drift is charged, flown across a gap, and let go of on landing.

### Star Dash, barrel roll, Air Roll and resets

Since v0.1.70, the user's list after Rocket Racing (docs/ui.md#settings for the buttons):

- **Star Dash** (`CarInput::dash`): a press with the stick a third or more to a side throws the car
  across the road toward the wall on that side, its sideways speed kept up to `dash_speed` (30 m/s)
  for `dash_time` (0.3 s), so it is pinned against the wall in a fraction of a second; the wall stops
  it as it stops any car. With the stick at rest, a **barrel roll**: `Car::roll` counts `roll_time`
  (0.6 s) down and the client turns the body once round its length about its middle
  (`weight.rs`), the car going on as it was. Another dash or roll waits `dash_wait` (0.8 s).
- **Air Roll** (`CarInput::air_roll`, `pitch`): held in the air, the nose turns at
  `air_roll_steering` (1, as on the road) of what the stick asks and the travel follows it at
  `air_roll_grip` (10 per second, against `air_grip` 5): the car really steers in the air. The stick
  pushed forward dives at `air_roll_dive` (30 m/s²) on top of gravity, pulled back holds the car up
  at `air_roll_lift` (35 m/s², under `air_gravity` 50): it glides, and only the thruster climbs.
- **Resets** (`CarInput::reset`): on its press, `Reset::AsPassed` puts the car back as it was when
  it crossed its last gate, where, how fast and which way (`Car::passed`), as Trackmania does;
  `Reset::Standing` puts it standing still on the gate, pointing down the road. Either keeps the
  turbo meter, fills the tank, and counts as a respawn for race progress. The client sends it only
  once its button has been held 0.75 s (1.5 until v0.1.18).

### Higher, and steered in the air

In v0.1.69, the user's word "Fais qu'on puisse voler plus haut, et davantage se diriger dans les
airs": `thrust_ceiling` 20 m instead of 10, so the thruster settles about 10 m up instead of 5;
`air_steering` 0.9 instead of 0.5, the nose turning nearly as much as the stick asks on the road;
and `air_grip` 5 instead of 2.5, the travel following the nose twice as fast. The autopilot still
laps the Odyssey in every style without a fall, and still flies the three shortcuts.

### Natural flight

In v0.1.53, the user's word "Il faut que les mouvements/trajectoires soient beaucoup plus
naturels", asked about flights and driving on the road.

**Heights in the air are the car's own.** `Car::climb` is how fast the car rises in the world.
On the road it is the road's own rise under the car, so a car that leaves a climbing road, by a
jump or rolling off a lip, carries that climb into the air, and one leaving a diving road falls
with it; a jump adds `jump_speed` to it. In the air the altitude is corrected every tick by
however much the road under the car rose or fell, so the car flies on over a dip and meets a rise,
the raised edge of a banked turn included: a car that takes off where the road turns flies into
the banking and lands on it. Until v0.1.53 the car rode the relief over the road while it flew,
and kept its own height only beside it. Landing, the cushion takes whatever the car fell with,
and it goes on with the road; on the client the body sinks onto its springs as the fall stops,
which is not counted as a hit.

**Nothing grips in the air.** The nose turns at `air_steering` (0.5) of what the stick asks on the
road, and the travel keeps its direction, following the nose at `air_grip` (2.5 per second, where
the road's grip is 30): half a second of full lock in the air turns the nose far further than the
path. A drift held through the air flies the same way. On landing the grip takes the travel to
the nose. The autopilot's flights over gaps are straight, so it loses nothing; a car flown off a
curve on the thruster now leaves the road where it used to follow it.

### Thrown into a drift, with a kick

Since v0.1.54, the user's word "Quand on fait direction + drift d'un coup, on doit avoir un joli
coup de braquage avant que ce redevienne lent et accentuer ou pas par les directions du joystick":
a drift started by a press of the button with the stick turned turns in with a kick. `Car::kick`
adds `drift_kick` (80 degrees per second at full lock and top speed, as much less as the stick is
less turned or the car slower) to the rotation the stick asks for; the rotation reaches it at
`drift_kick_acceleration` (1600 degrees per second per second) on top of the car's weight, and
the kick fades out at `drift_kick_fade` (320). Traced at full lock from top speed: the rotation is
at 90 degrees per second after 50 ms (10 without the kick), 118 at 0.1 s, back to the drift's own
by 0.5 s; the travel has turned 25 degrees at 0.4 s instead of 7. After it the drift is as slow
as ever, and the stick tightens or opens it. A drift the car breaks into by turning hard has no
kick. In v0.1.55 `drift_kick` went down to 25, the throw being mostly the body's (see
[A pivot](#a-pivot-not-a-sharper-turn)), and in v0.1.57 the three numbers became `drift_kick_time`
(see [Fewer drift numbers](#fewer-drift-numbers)). The autopilot holds the button while the kick lasts: catching it with the stick otherwise
ended the drift it began, and it threw some seventy drifts a lap instead of fifteen.

### A pivot, not a sharper turn

In v0.1.55 the user insisted: "ça tourne trop vite quand on drift, et on doit vraiment avoir une
rotation de la voiture sur son axe beaucoup plus claire". The drift's path turned at up to
111 degrees per second at top speed, and the kick of v0.1.54 made it turn faster still, while the
body, swung out at 45 degrees per second at most and slowed past 15 degrees, was barely seen to
pivot. Now the turning is the body's and the path stays calm:

- the path: `drift_radius_tight` 44 m instead of 30 (75 degrees per second at top speed, the
  button still pulling it to 31 m), the kick on the path down to `drift_kick` 25;
- the body: `drift_angle` 55 degrees instead of 36, swung out at `drift_swing_rate` 140 degrees
  per second (45) with `drift_swing_acceleration` 400 (120), the knee at 35 degrees with a share
  of 0.6, so the car is seen sideways rather than slightly askew;
- the throw: a drift started by a press with the stick turned throws the body round on its own
  axis at `drift_kick_swing` (200 degrees per second at full lock and top speed) on the very tick,
  braking onto its angle: 25 degrees at 0.15 s, 44 at 0.3 s, 55 at 0.5 s, where it was 6 degrees
  at 0.25 s. A drift broken into by turning hard has no throw: its swing still gathers at
  `drift_swing_acceleration` from where the nose had unscrewed to, as the tests of the swing's
  gathering check, though at 400 that takes it to 37 degrees a quarter of a second after it breaks
  away and 55 at half a second;
- out of it, `drift_exit_share` 0.3 instead of 0.5, the bigger angle closing faster.

Traced at full lock from top speed: the path turns 2, 5, 8, 12, 16, 20 degrees at 0.05 to 0.3 s,
where it turned 3, 9, 15, 20, 25, 29 in v0.1.54, with the strong kick on the path. The autopilot laps
the Odyssey gripping in 84.2 s and drifting in 81.2 s, clean; six ticks late it now straightens
out of any drift before a gap, having flown one off the road sideways.

### Fewer drift numbers

On 2026-11-16 (v0.1.57), the drift had 27 numbers in `car.ron` and nobody could say what each
one still did. Each was measured with the shipped tuning, at full lock from top speed: a drift
thrown with a tap, thrown with the button held, broken into without it, let go of after a
second, and carried over through an S. Eleven went:

- **Doing nothing.** `drift_swing_knee` and `drift_swing_knee_rate` changed no figure in any of the
  five: braking onto 55 degrees at 400 degrees per second per second already keeps the body under
  the knee's rate past 35 degrees. `steering_response` and `drift_steering_response` at 1000
  instead of 60 moved nothing by more than a degree: `yaw_acceleration` was already the
  smoothing.
- **Three numbers for one effect.** The kick's own rotation, `drift_kick` 25 degrees per second
  fading at `drift_kick_fade` 320, added about one degree of turn. What turned the car in was
  `drift_kick_acceleration`, which lifted the car's weight from 200 to 1800 degrees per second per
  second for the tenth of a second the kick lasted: without it, the path had turned 24 degrees at
  0.5 s instead of 35. Now `drift_kick_time` (0.1 s, scaled by how far the stick is turned and how
  fast the car goes) lifts the weight by `DRIFT_KICK_WEIGHT` (nine times) and nothing else. It is
  close to a switch: anything from 0.06 s gives the same figures, the rotation having reached
  what the stick asks by then, and 0 is no kick.
- **Thresholds, not feel.** `drift_min_speed` (12 m/s), `drift_exit_angle` (8 degrees),
  `drift_button_tighten_time` (0.4 s; its effect never reached 2 degrees) and
  `drift_wall_tolerance` (3 m/s) became constants beside `DRIFT_PRESS_STICK`. They no longer
  hot-reload.

What stayed and why: `drift_swing_rate` matters only carrying a drift over through an S, but
there it does (0.82 s to swing 45 degrees past the line, 0.77 s without it). The figures after,
against before: tapped, the body at 18, 38 and 55 degrees at 0.1, 0.25 and 0.5 s and the path at
4, 15 and 34 degrees (5, 16, 35); the path at 110 degrees at 1.5 s, and 94 at 1 s with the button
held (both unchanged); broken into, unchanged; let go of, 0.47 s and 25 degrees, unchanged; carried
over, 0.82 s, unchanged. The sharpest change of the rotation from one tick to the next, thrown,
fell from 27 to 18 degrees per second. `the_shipped_drift_keeps_its_measured_feel` replays these
on the shipped `car.ron`, the other tests running on an older car of their own
(`test_support::tuning`).

### A held drift pays

In v0.1.78 (protocol 41), the user's word: "actuellement forcer le drift n'est pas utile, on a meme
pas trop envie de l'utiliser tant il déporte vite sur le coté. Il doit moins faire déporter sur le
coté, il faut que ce soit une mechanic centrale pour faire du boost/vitesse."

Measured first, at full lock from top speed (58 m/s): held, the drift's path turned at 105 degrees
a second against 75 for a tap, the body swung its full 55 degrees across, the car lost 2.6 m/s in
two seconds, and the charge built no faster than a tap's. Holding the button threw the car round
and slowed it for nothing.

Now, held:

- **It pays.** The charge builds `drift_button_charge` (1.7) times faster: 2.4 s of charge after a
  second against 1.45 for a tap, so the most a drift pays, now `drift_max_boost` 1.7 s instead of
  1.2, comes after about 1.5 s held.
- **It stays under control.** The body swings out to `drift_button_angle` (0.65) of `drift_angle`,
  36 degrees, the share coming in over the 0.4 s the button's tightening takes, so a tap still
  pivots fully: held, the body pivots to 48 degrees and settles at 36 by 0.8 s. The curve tightens
  a little (`drift_button_tighten` 0.9, 0.7 before): 83 degrees a second at full lock.
- **It costs nothing.** `drift_button_drag` is 0 (1.5 before) and `drift_button_drag_ramp` 0.25
  (0.5): 57.6 m/s after a second held, as a tap.

The drift test (`the_shipped_drift_keeps_its_measured_feel`) holds the new figures: the held path
at 81 degrees after a second, the body at 36, no speed lost, the charge 1.67 times a tap's, and an
S carried over on the button in 0.6 s to 30 degrees past the line.

Banking boost this way is part of the game (the user's word on 2026-11-23: "une part du gameplay
du jeu est d'accumuler du boost de drift de cette manière"): into a drift, then the stick brought
back to the middle with the button still held. Checked in v0.1.10 with the shipped car
(`a_held_drift_survives_a_recentred_stick_with_the_shipped_car`): the drift lives on for as long as
the button is held, the stick dead center or resting up to 0.45 against the drift, charging all the
while, and pays out once the button is let go of. Nothing needed changing. On the 300 m test road
the car meets a wall after about 2.5 s of a drift carried so, and a drift into a wall is lost:
that, not the stick, is what ends one.

### The last third charges slower

Since v0.1.19 (the user's word on 2026-11-23: "Le dernier tier de la jauge de drift devient
dégressif"; asked whether it was a bug or a request, they answered a request), a long drift earns
less and less. The charge pays a boost from `drift_min_charge` (0.3) to where it pays the longest,
`drift_max_boost` (1.7 s) at `drift_boost_rate` (0.5 s a second), a charge of 3.7. Over the first
two thirds of that range it grows as before; over the last third its rate falls from whole to
`DRIFT_LAST_THIRD_RATE` (0.4, a constant in `car.rs`, so no protocol change) at the end, the gauge,
which reads the charge, slowing with it. The turbo meter still fills at its usual rate. Held at
full lock with the shipped car, the last third takes about 1.4 times as long as the one before
(`the_last_third_of_a_drift_charges_slower_and_slower`). To be judged: the 0.4, and where the
slowing starts.

### Pressed again in a drift

In v1.0.0-rc6 (protocol 45), the user's word: "Quand on spam le drift en virage, ça doit faire des
à-coups supplémentaires. Quand on appuie sur le drift dans le sens opposé du virage, ça doit nous
remettre droit." A press of the button already in a drift (on the road; the air holds a drift as
it is) now does something, decided by the stick on the tick of the press:

- **Into the turn** (the stick at least `DRIFT_PRESS_STICK`, 0.2, toward the drift): a jolt. The
  rotation is thrown `drift_tap_yaw` (30 degrees a second) further into the turn and the body's
  swing `drift_tap_swing` (60 degrees a second) further out, which the car's weight
  (`yaw_acceleration`, the swing's braking) then takes back. Pressed again and again, it jolts
  every time (`pressing_again_in_a_drift_jolts_it`).
- **Against the turn** (the stick at least `DRIFT_SWITCH_STICK`, 0.5, the other way): the drift
  ends, paying what it built as any end does, the rotation drops to `STRAIGHTEN_YAW_KEPT` (0.3) of
  what it was, and the body swings back toward the line at `drift_kick_swing` (130 degrees a
  second): the car comes straight (`a_press_against_the_turn_straightens_the_car`).
- **The carry-over stays a hold**: with the button held through, the stick against the drift still
  carries it over to the other side with its charge. Only a fresh press against straightens.

The autopilot holds the button with some hysteresis (it lets go only once the stick falls under
0.7 into the drift), so it does not press again by accident.

### Heavier, turned about its front

v1.0.0-rc.24, the user's words on 2026-11-30, after rc.23: "il y a un effet bizarre, comme si l'axe
de rotation de la voiture n'était pas au bon endroit", then "les trajectoires doivent faire plus
naturelles et plus lourdes". Two things, one drawn and one simulated.

- **The body turns about its front** (`race::swing_offset`, `SWING_PIVOT` 1.6 m): the body angle
  across the travel (`Car::body`, a drift's and the gripping car's unscrewing) was drawn turned
  about the car's middle, so the nose dived into the turn as far as the tail swung out and the car
  spun on a pin under the chase camera. Now the point 1.6 m ahead of the middle stays on the line
  the car follows and the tail steps out, as a car whose rear lets go; the trail and the drift
  marks are laid from the body as drawn. The simulation is unchanged: what it calls the car's place
  is still the middle.
- **Heavier**: `yaw_acceleration` 360 (600 since rc14, 200 before), `steering_rate` 17 (22), and
  the chase camera back behind the car at 5 per second (7). At half lock the rotation reaches its
  rate in a quarter of a second instead of 0.15, and let go of, the path turns 3.4 degrees on (2.4
  at rc14, 6 at rc13, which the user found soapy); the slide is unchanged (`grip` 45). Measured with
  `how_the_shipped_car_turns`; `the_shipped_drift_keeps_its_measured_feel` holds the new figures
  (a drift broken into at full lock 31 and 50 degrees round at 0.5 and 0.75 s, 35 and 53 before; let
  go of, 17.5 degrees on).

### Rocking, and the drift drawn wide

v1.0.0-rc.25, the user's word on 2026-12-01, having found rc.24's handling and garage "beaucoup
mieux": "On dirait que la voiture se balance, et qu'en plus elle déporte encore trop sur le côté
dans certains cas en situation de drift". Traced tick by tick on the shipped car in five ways into a
drift (`how_the_shipped_drift_moves`, run by hand): the path itself never slid (the travel always
on the drift's curve, 0 degrees off), so what moved was the body, in four ways.

- **At the end of every drift the body swung 5 degrees past its line, and back**: ending the drift
  hands a share of the body's angle to the path at once (`drift_exit_share`), but left the swing's
  speed whole, too fast to stop in what was left. `Car::end_drift` now slows the swing by the same
  share; the body comes into line and stays.
- **A held drift's body swung out to 44 degrees, back to 35, and settled at 36**: the held angle
  (`drift_button_angle`) set in over 0.4 s while the body was already on its way to the full one.
  It now holds from the press, and a tap, let go of within a few ticks, swings on to the full angle,
  so a tap still pivots fully (`Car::drift_angle`). A drift carried over on the held button now
  takes 0.80 s, not 0.85.
- **The springs felt the drift's turn in the body's frame** (`weight.rs`): as the body swung 55
  degrees across, the turn's push went from the roll into the pitch, so every drift dipped the nose
  and set it back again. They now feel the push along the path and lean the body about the path's
  own axes: a drifting car leans to the outside of its turn however far it is swung, and its nose
  stays level (`a_swung_body_leans_out_of_its_turn_without_pitching`).
- **The drift drawn wide**: the pivot of rc.24, 1.6 m ahead, drew a body 55 degrees across 1.3 m
  outside the line the camera looks along. `SWING_PIVOT` is 0.9 m: 0.75 m at most, the tail still
  stepping out.

Left as it is: easing the stick from full to half lock in a drift still carries the body 4 degrees
past its new angle and back, its swing already under way, as a heavy body would.

### Held by the road

v1.0.0-rc.26 (protocol 50), the user's word on 2026-12-01, after rc.25: "Améliore la mania. Il faut
qu'il y ait une force d'adhérence avec la route". Asked where the car did not hold, they named all
four places offered: in a drift, in a gripping turn, by speed, and vertically. The path itself
hardly slid (`grip` 45; a drift follows its curve exactly), so what read as a car not held was
mostly its body swung off its travel. One number, `downforce` (0.35), an aerodynamic hold growing
with the square of the speed up to top speed: `Car::load` is 1 at rest and `1 + downforce` at top
speed and beyond. Everything it does is divided or multiplied by that load:

- **Gripping**: `grip` times the load, and the nose unscrewing into a turn (`grip_swing_angle`)
  divided by it, the breakaway angle (`drift_entry_angle`) too, so full lock still breaks into a
  drift at 0.3 s and three quarters lock still does not. Measured at top speed
  (`how_the_shipped_car_turns`): at half lock the body 3.7 degrees off the travel (5.0 before) and
  the slide 0.4 (0.7); at three quarters 5.5 and 0.6 (7.3 and 1.0).
- **Drifting**: the body's angle across the travel divided by the load, the tyres biting: at top
  speed 41 degrees (55), a held drift's 26.5 (36). The drift's curve is untouched, read as the share
  of that angle the body has swung. A tapped drift is 40 degrees round at 0.5 s (48), let go of it
  grips again in 0.48 s (0.58), turning 14.5 degrees on (17.5), and carried over through an S its
  body is 20 degrees past the line in 0.63 s. A drift slower than top speed swings further, the
  hold being lighter.
- **Vertically**: over the road and off the thruster, a car coming down from a hop is pulled down
  harder by the same share (`air_gravity` 70 becomes 94.5 at top speed), so it rises as high and
  lands sooner and firmly; over a gap nothing holds it, so falls and flights over the void are as
  they were.
- **Drawn** (`weight.rs`): the load presses the body onto its springs (`HOLD_PRESS`, 5 cm lower at
  top speed), its roll out of a turn divided by it, the heave damped to 0.75 (0.55) so it settles
  rather than bobbing; in the air nothing presses it.

`the_road_holds_a_fast_car` checks each of them against the same car with no hold. To try in
`car.ron` while driving: `downforce` from 0.2 to 0.6; 0 is the car of rc.25.

### A press held against the drift keeps it

v1.0.0-rc.24 (protocol 49), the user's word: "quand je braque pour revenir dans l'axe en maintenant
tout de suite après le drift, ça me sort du drift alors que ça devrait pas". Since rc6 a fresh press
of the drift with the stick against the turn ended the drift and straightened the car on the very
tick, which is also the press of a player steering back toward the line and holding the button to
stay in the drift. Now the press is told apart on letting go (`Car::drift_against`, `DRIFT_TAP` 0.2
s): let go of within it, it was a tap and straightens the car as before, on the release; held past
it, the drift goes on, carried over to the other side if the stick is still well against it, held
in line otherwise. `a_press_held_against_the_drift_stays_in_it` drives the user's case.

### Crisp, not soapy

v1.0.0-rc14, the user's word on 2026-11-25, having driven rc13: "la voiture est savonneuse dans
ses trajectoires, insiste bien là-dessus". Measured first on the shipped car, gripping from top
speed (`how_the_shipped_car_turns` in `car.rs`, run by hand), three things made the path soft:

- **The rotation gathered and died slowly** (`yaw_acceleration` 200°/s²): at half lock the path
  had turned 0.8 degree after a tenth of a second, and let go of, it went on turning for 0.4 s,
  6 degrees more, the turn dying at 48, 40, 31, 21, 11°/s from one twentieth of a second to the
  next.
- **Steering alone broke into a drift**: at three quarters lock the nose unscrewed past
  `drift_entry_angle` (11, `grip_swing_angle` 16) after 0.4 s, without the button; the body swung
  50 degrees across and the path went on turning 18 degrees after the stick was let go.
- **The body unscrewed 8 degrees at half lock** while gripping, drawn as if the car slid.

And what is drawn added to it: the body's roll rocked out of every turn (1 Hz, damped 0.4, up to
9 degrees) and its pitch bobbed (damped 0.35), the car riding like a boat.

Now, in `car.ron`: `yaw_acceleration` 600, `steering_rate` 22 (14), `grip` 45 (30),
`grip_swing_angle` 10 and `drift_entry_angle` 8.5. In `weight.rs` the roll at 1.8 Hz damped 0.8 up
to 5 degrees and the pitch at 1.8 Hz damped 0.7; in `camera.rs` the camera back behind the car at
7 per second (5). Measured the same way:

| | before | after |
| --- | --- | --- |
| path at 0.1 s, half lock | 0.8° | 2.3° |
| path at 0.1 s, full lock | 0.8° | 2.7° |
| path turned on after letting go of half lock | 5.8° | 2.4° |
| turn rate let go of 0.6 lock, each 0.05 s | 48, 40, 31, 21, 11, 4°/s | 39, 15, 5, 2°/s |
| slide at three quarters lock | 1.4° (then a drift) | 1.0° |
| body unscrewed at half lock | 8° | 5° |
| three quarters lock | breaks into a drift at 0.4 s | grips, 65°/s |
| full lock | breaks into a drift at 0.4 s | breaks into a drift at 0.3 s |

The drift itself is untouched but for what crisper steering brings: a tapped drift's path is 2
degrees further round at 0.25 and 0.5 s, a drift broken into at full lock has turned further by the
time it breaks (35 degrees at 0.5 s, 23 before), and one let go of turns on 15 degrees, not 21.5;
`the_shipped_drift_keeps_its_measured_feel` holds the new figures and now lists every one that
moves. The Hippodrome is still lapped in every style without a fall, drifting faster than gripping.
To be judged: all of it; to try in `car.ron`, `yaw_acceleration` (600; 400 to 900),
`steering_rate` (22; 18 to 30) and `grip` (45).

### Star Fly, at once and out of a fall

(v0.1.80.)

In v0.1.80 (protocol 42), the user's word: "si on se laisse tomber dans le vide, on ne peut plus
utiliser le star fly" and "on sent comme un input lag dans le saut/thrust". Nothing in the
network was late (input to screen stays about 33 ms); the waits were in the simulation:

- **A fall.** The thruster was dead once the car had sunk 0.6 m (`LIP`) under the road's level
  between the walls, which a car rolling into a gap does about 0.15 s after the lip. It is now dead
  only under the slab of the road itself; in a gap, as beyond the walls, Star Fly lights and can
  carry the car back up onto the road (`star_fly_climbs_back_out_of_a_fall`), and the gap's
  landing rule is unchanged (a car still under the lip when it reaches the road has hit its edge).
- **Star Fly from the road** lit without the ignition's kick, so the car crept off the road
  (under 1 m/s of climb on its first tick). It now lights with the kick: 7 m/s up on the very
  tick of the press.
- **Star Fly pressed on its own in the air**, during a hop or a fall, lights at once. Only the
  thrust held together with the jump, from the jump's press, waits `thrust_delay`, so a tap of a
  key or button doing both still only hops; that wait is 0.15 s instead of 0.2.

### Heavier, skating, less thrown aside

In v1.0.0-rc1, the user's word: "Le Drift est bien mieux, mais 'allourdi' encore plus, fais encore
plus 'patiner', et moins déporter vite sur le coté". The body still pivots its full 55 degrees across
the travel, which is what skates, but slower: `drift_kick_swing` 130 (200), `drift_swing_acceleration`
260 (400), `drift_swing_rate` 100 (140); and the path turns less, `drift_radius_tight` 52 (44).
Tapped at full lock from top speed, the body is out 11, 26 and 48 degrees at 0.1, 0.25 and 0.5 s
(18, 38, 55), the path turns 97 degrees in 1.5 s (110), held 70 in a second (81); the price: a drift
ends 0.58 s after the stick straightens (0.47), and an S carried over on the button takes 0.85 s
(0.6). `the_shipped_drift_keeps_its_measured_feel` holds the new figures.

### The hop, higher and snappier

In v1.0.0-rc1 ("Le jump doit mener un peu plus haut et etre plus vif"): `jump_speed` 14 (10) and
`air_gravity` 70 (50), 1.4 m up in 0.2 s; `thrust_acceleration` 140 (100), so the thruster hovers
as high as before. Every shipped circuit is still lapped in every style without a fall.

### The Star Dash onto a wall

In v1.0.0-rc1, the user's word: "Le dash doit plaquer completement la voiture vers la surface visée,
sauf si c'est trop loin, dans ce cas ca fait juste un tonneau et un décallage léger [...] orienter
la voiture pour que ses roues épousent parfaitement la surface quand la voiture la touche". A press
with the stick to a side measures the wall on that side straight across from the car
(`Car::wall_distance`); within `dash_reach` (16 m) the car is thrown at it at `dash_speed` (40 m/s)
for the time that takes, at most `dash_time`, and lands on it rather than into it: the wall takes
what the dash carried across and nothing of its speed along it, and the car stays pressed there
for `dash_press` (0.6 s, `Car::pressed`). The client rolls the body a quarter turn over its edge on
that side as it crosses, so its underside lies flat on the wall when it touches
(`Car::press_share`, `weight.rs`), and back over the last 0.2 s. A wall farther off, or none
(a breach, a gap, the air), makes it a barrel roll toward that side that moves the car over for
`dash_nudge` (0.04 s, about 2 m). With the stick at rest, a barrel roll in place, as before.

### Out of a drift, on a curve

Until v0.1.53, a drift whose stick came back to the center ran on straight while its body alone
swung back into line over most of a second: a car sliding sideways down a straight line. Now, as
the body swings back, the travel turns to meet it by `drift_exit_share` (0.3 since v0.1.55, 0.5
before) of the way the body
closes, the nose drawn where it would have been, and when the drift ends that share of what is
left becomes a slide the grip takes up: the car comes out of its slide on a curve, as a real one
does. It also comes back into line sooner, the gap closing from both ends. `0` is the old way.
The value was chosen by the autopilot: at 0.3 and 0.35 a client six ticks late grazed a wall
once a lap gripping, at 0.4 it fell once drifting; at 0.5 it lapped clean. v0.1.55 brought it
down to 0.3, the bigger drift angle closing faster.

### A little higher

In v0.1.5, the user's word "Le jump doit nous faire monter un peu plus haut": `jump_speed` 16 instead
of 14, gravity in the air unchanged (70): the hop rises **1.8 m in 0.23 s** instead of 1.4 m in 0.2 s
and is down 0.46 s after the press. The thrust held with the jump still lights after `thrust_delay`
(0.15 s), before the top.

### Snappier

In v0.1.50, the user's word "Arrange le saut, pour qu'il saute plus vif": the hop leaves the road
at 10 m/s instead of 6 and is pulled back at 50 m/s² instead of 28, so it rises **1 m in 0.2 s**
and is down again 0.4 s after the press, where it rose 0.64 m in 0.21 s and took 0.43 s. It goes
half as high again in the same time, and no longer hangs at the top. The thruster comes in after
0.1 s instead of 0.15 and pushes at 95 m/s² instead of 46, a net 45 m/s² off the road instead of
18: the car is about 2 m up a quarter of a second after the press, 3 m after 0.4 s, and hovers
about 3.8 m up. A hop clears a little
less road than it did, 23 m at top speed against 25. The hop stays under the walls (1 m against
1.4): only the thruster lifts a car over them.

### Off the road

Since v0.1.50, the user's word "Il ne faut pas de mur invisible mais on doit détecter quand le
joueur part trop en sucette pour le faire respawn après un petit compte à rebours".

**The walls hold a car no higher than they are.** `WALL_HEIGHT` is 1.4 m, the height the client
draws them, and a car collides with them while its altitude is under 1.2 m, its hull riding a
little over the road. Higher, it flies over, and beyond the walls it has left the road. So has a
car that drives through a [breach](tracks.md#breaches), where a wall is missing, or onto a
[gap](tracks.md#gaps).

**Where there is no road there is nothing to come down onto.** `air_gravity` pulls the car down,
past the level of the road if nothing stops it, and once it has sunk past `LIP` (0.6 m) under a
road it can no longer land on it. A car in the air keeps its own height, over the road as beside
it (since v0.1.53, see [Natural flight](#natural-flight)): its altitude is written from the
nearest road, and is corrected by however much that reference moves, so the car's real height
never jumps when the road under it rises or falls, or another part of the lap becomes the nearest. The thruster
still works out there, pushing toward its ceiling over whichever road is nearest, so a car can
climb toward a road that stands higher; only between the walls, under the road or in a gap, is a
sunk car beyond its help. The car lands on any road it is over and no higher than, whatever its
speed down: only a car already under the lip has missed.

**Off its course, a car is counted out.** A car is on its course when it is between the walls,
not sunk under the road, and on the stretch of the lap between the last gate it passed and the
next (`Track::on_course`; over a gap it is jumping counts). Otherwise `Car::astray` counts the
seconds, and at `ASTRAY_SECONDS` (2.4) the car is brought back to the last
[checkpoint](tracks.md#checkpoints) it passed (`Car::checkpoint`), on the centerline, heading
down the road at `RESPAWN_SPEED_SHARE` (0.6) of top speed, with its turbo meter and a full tank,
and nothing else of what it was doing. Back on its course before that, the count is forgotten:
2.4 s is long enough to fly a [shortcut](tracks.md#the-circuits-before-it), 140 m at top speed, and short
enough that nobody waits for a car gone for good. A car that has fallen `FALL_BELOW` (15 m) under
the lowest road of the track is brought back at once, there being nothing left under it.
`Car::respawns` counts the times, so the server's progress knows the car was moved rather than
driven.

It is all in the car, so it is predicted like the rest. The HUD counts it down, 3, 2, 1, over
OFF TRACK, or MISSED CHECKPOINT for a car on a part of the road its lap does not have it on yet,
then says BACK ON TRACK; the camera goes with a car beside the road all the way up or down, and
still watches one falling through a gap drop away from 4 m under the road; the shadow and the
light under the car are drawn only where there is road to throw them on.

A car passes the next gate of the lap, and only the next, when a tick carries it across forward by
less than `MAX_STEP`, over the road: gates are passed in order or not at all, and never from
beside the road. The HUD says quietly that one was passed, without its number.

### Accelerating, no brake

The game is full speed all the time: there is **no brake and no reverse**, only an accelerate
button. Acceleration fades linearly to zero at `top_speed`, so the car approaches top speed
smoothly instead of hitting a ceiling. Letting go of the button coasts to a stop.

Above `top_speed`, the car keeps its **momentum**: whatever put it there, a boost or a dive, the
excess fades by `overspeed_drag`, a share of itself every second, a lot of it quickly and the last
of it slowly, as air would hold back a heavy car. With the shipped 0.35 and a top speed of 58 m/s,
a boost that took the car to 75 m/s leaves it at about 70 a second after it ends and 64 three
seconds after, where before the car had weight it was back at top speed within two seconds. Coasting still applies on top of it when the accelerator is let go.

Pressing the accelerator right at the start of a race gives up to `start_boost` seconds of boost,
graded from S to E (see [Lobbies](lobbies.md#the-start)).

### Inputs

Inputs are quantized (booleans to accelerate, to drift, to fire the turbo, to jump and to thrust,
an `i8` for steering) before they reach the simulation. They are a few bytes on the wire, and both sides simulate from the same integers
instead of floats that could differ in their last bits.

### The phone, calibrated

v1.0.0-rc.37, the user's word on 2026-12-04, starting to calibrate the handling from a phone (the
Android app): "A la fois ça peut savonner a la fois ça peut paraître rigide hors drift". Asked,
soapy was all three of slow to turn in, turning on after the thumb let go and sliding out, and
rigid was all or nothing. Measured at top speed on an open road with rc.36's tuning, a gripping
car hardly slid (0.4 degree of path at half lock, 0.7 at 0.85); what slid was a drift nobody had
asked for: the car breaks away by itself from about 87 % of full lock, and a thumb a little past a
button's middle asked for 90 %. Such a drift turned on 14 degrees and for almost half a second
after the thumb let go, against 5.6 for three quarters lock gripping.

- **On the phone** (`ui/touch.rs`, [Interface](ui.md#the-controls-over-the-race)): the hardest
  turn a thumb asks for is 0.82 of full lock, as hard as the car grips and no harder, and the turn
  grows faster than in proportion as the thumb rolls outward, 0.43 on a button's middle where it
  was 0.75. The drift is the drift branch's.
- **For everyone** (`car.ron`): `steering_rate` 17 to 20 and `yaw_acceleration` 360 to 480, the
  weight of rc.24 lightened a quarter. At 0.43 the rotation is there in 0.10 s rather than 0.13
  and turns on 1.7 degrees after letting go rather than 2.1; at 0.82, 0.13 s rather than 0.17 and
  4.9 degrees rather than 6.6. A drift broken into at full lock has turned 33.6 degrees by half a
  second (31.2).

To be judged on the phone: the curve (`STEER_CURVE`, `STEER_MAX`, `STEER_FULL` at the head of
`touch.rs`, and the steering sensitivity in the settings), and the weight in `car.ron`, which the
**Tune the car** workflow puts online in a minute.

### Steering from each device

The simulation takes one number for the steering, from full left to full right, and three kinds
of hands give it. The client shapes each before it becomes an input (`client/src/controls.rs`,
v0.1.21), so the car underneath is the same for everyone and only what the hands can say differs:

- **A stick** gets a dead zone of 0.1, so a worn stick resting a little off center does not steer
  the car into a slow drift across the road, and full lock at 0.94, which a stick pushed at an
  angle, its thumb also rising, never quite reaches at its rim. Between the two it is in
  proportion, as before: the handling with a gamepad was judged right, and only its ends change.
- **Keys and the D-pad** say left or right and nothing between, so every tap was a full turn of
  the wheel, and at top speed a key held for a moment broke the car into a drift. They now ease in:
  half lock on the press, then 2.5 more per second, full lock 0.2 s later, in steps of a tick so a
  held key sends no more inputs than the server has ticks. A tap is a correction and a held key a
  turn; holding it still breaks into a drift, a little later. Releasing goes straight to the
  center, the car's own `steering_rate` easing it back. With both directions held, the last one
  pressed steers, as on a touchscreen, rather than the two cancelling out.
- **Thumbs on a screen** say how hard by where they rest (see [Interface](ui.md#the-controls-over-the-race)).

Every action has a second key, and by default the arrow keys and the right Shift work as W, A, D
and Shift do, for whoever's hand falls there. The devices still add up: whichever is used drives. Which
key and which button does what is the player's to change ([Interface](ui.md#settings)); what
follows names the defaults.

The turbo is E or the down arrow on a keyboard, never Control, which with W held closes a
browser's tab, and which a page does not let a player bind either; Y, the top face button, on a
gamepad; and the left branch of the cross on a touchscreen. The drift is Shift or the right
Shift (Space until v0.1.48, when the jump took it), and the right trigger on a gamepad (the user's
choice of 2026-11-11; it was X, with the turbo on A or the left bumper). The jump and the thrust
share Space, Q and A / cross. A trigger counts as held from a third of its travel, well before Bevy calls it
pressed at three quarters: a drift is tapped into, and nobody taps a trigger to its stop.

Each device also says what happened, for eyes that are on the road: a gamepad rumbles on a wall hit,
harder and longer the more speed it took (from a quarter to full strength, 85 to 160 ms, at most
every 0.3 s), with a light tick of its high motor when the car breaks into a drift, a short
roll of both motors when a boost fires, and a hard kick of both, a third of a second, for the
turbo; a phone's vibration motor does the same on Android.

### Slopes

The road is a height field over the plane (see [Tracks](tracks.md#relief)): the car still moves in
two dimensions, and the track tells it the height and uphill direction under it, the relief and the
banking together. Each tick, gravity
pulls the car downhill by `gravity × gradient / (1 + |gradient|²)`, the horizontal part of the pull
on a body resting on the surface. It comes before the grip, which then holds against it the way
tires would.

In a banked turn that pull points to the inside of the turn: a slow or coasting car drifts down
the slope, and at speed it helps hold the line, a little. With the current grip the effect is
modest (the autopilot lapped the banked hippodrome, a circuit the game no longer ships, in 15.02 s
against 15.12 s flat); `gravity` in `car.ron` scales it, and 0 makes the relief and the banking
purely visual.

Along the road the same pull slows a car climbing and speeds one diving. Flat out, a climb costs
speed where the engine's push, which fades to nothing at top speed, meets the pull: on a 15% climb
the shipped car settles at about 54 m/s instead of 58. A dive carries it past top speed, to where
the pull meets the momentum fading: `top_speed` plus the pull over `overspeed_drag`, nearly 7 m/s
over on a 25% grade with the shipped tuning. On the skyway, at 40 m/s, the gripping autopilot
reached 42 m/s at the foot of the dive, where it never went past 40 before the car had weight.

Only the planar motion is simulated, and that pull is all the slopes do on the road: a crest taken
flat out does not throw a car into the air. A car leaves the road only by jumping or off a lip,
and then carries the road's own climb with it (see [Natural flight](#natural-flight)).

Since v1.0.0-rc10, when the slopes allowed went from 25 to 40 degrees, a car on the road covers
its speed along the road rather than across the plane: it moves `1 / sqrt(1 + s²)` of its velocity
across the plane each tick, `s` the slope along its travel (`travel` in `Car::step`). Up or down a
slope of 25 degrees that is 9% less of the plane, at 40 degrees 23%; until then a car ran its
speed across the plane, seen going faster on a slope than its speed said. In the air nothing
changes. The shipped circuits' laps grew by a little on their steep stretches, and the drifting
autopilot on Cascade, the mountain road, grazed a wall 4 ticks instead of 3 (the test's budget
for a graze is 5 since).

Where the road passes over itself, the slope and the height are those of the road the car is on
(see [Tracks](tracks.md#crossings)).


### Walls

The road is bounded by walls at half the width from the centerline — the width the road has at the
car, which a bottleneck pinches in (see [Tracks](tracks.md#bottlenecks)). The car collides as a
circle of `collision_radius`: if it overlaps a wall it is pushed back along the direction from the
centerline, the speed going into the wall is removed (a `wall_bounce` share of it comes back), and
scraping along the wall slows the car down (`wall_friction`), for as long as it leans on it: a
car running along a wall without going into it, by less than a centimeter a second, only brushes
it and loses nothing. Where the road is pinching in, that
push is the bottleneck squeezing a car that hugs the wall toward the middle of the road.

The hit itself rubs too: it takes speed along the wall, `wall_impact_friction` m/s for every m/s it
takes into it, as friction does in an impact. A graze costs little and a blow at an angle a lot:
at 40 m/s and 15 degrees, the stick left alone, the shipped car falls to 32 m/s, where it used to
keep 38, and being slow to get back up to speed, it is still more than a meter per second down
four seconds later.

The wall also **deflects** a car that grips (2026-11-11): on every tick it runs into the wall,
its nose comes round toward where the hit sent it, along the wall and a little off it with the
bounce, at `wall_alignment`, 60 per second, nearly all the way in three ticks. Without it the
nose stayed pointed into the wall, the grip kept driving the car back into it, and every tick was
another hit, each rubbing off a fortieth of the car's speed, until the player steered away: left
alone after a hit at 7 degrees and 35 m/s, the test car was down to 15 m/s two seconds later,
and is now at 30. A shallow hit cost more than a square one. The picture does not jump with the
car: the body (`Car::body`) is left pointing where it did and swings back into line in its own
time, the way it takes over the slide when a drift starts. Only the way the car was already going: one
that hits head on, or stands against the wall, is left to turn away by itself. Until v0.1.44 a
hit hard enough to break the car into a drift, from about 9 degrees at speed, already followed
the wall, a drift's heading being its travel; since then a body left across by a wall starts no
drift, so the deflection is what turns every gripping car that hits.

Cars do not collide with each other yet.

### Race progress

How far a car has driven, which lap it is on and how cars rank are in `sim::race`, described with
the race rules in [Lobbies](lobbies.md#progress-laps-and-finishing).

## Tuning

Every number above lives in `CarTuning` (see the field documentation in `sim/src/car.rs`).
The server loads it from `server/data/car.ron`, shared by every lobby, and reloads it within a
second of every save, so the
feel can be tuned while driving, without recompiling or reconnecting (see
[Game data](architecture.md#game-data)).
`CarTuning::validate` rejects values that would break the simulation, such as a zero radius.

Since v1.0.0-rc.37 the **Tune the car** workflow (`.github/workflows/tune.yml`) puts `main`'s
`car.ron` on the machine and nothing else, in about a minute, for calibrating in rounds while the
user has no PC; the clients follow, the tuning being sent to them with the lobby's state.

## Autopilot

`sim::autopilot` drives toward a point ahead on its line, at full speed. It is not an
opponent: it exists so tests can prove a circuit is drivable — a full lap, fast enough, without
touching a wall — and so the client can drive itself for unattended checks.

It drives in one of two styles, and they differ only in the button: `Style::Grip` never touches
it, `Style::Drift` taps it into the turns. Gripping can still drift, since turning hard enough
breaks the car away without the button, which on the skyway it did once a lap from v0.1.35 and
seven times from v0.1.44; so the two laps measure what the button is worth.

Both decide from the road ahead rather than from their own steering: the drifting style taps the
button, with the stick into the turn, when the road turns by more than 0.25 rad over the next
16 m. A press is a press, so a tap that came too early to start anything is let go of and made
again. `LapReport` counts drifts, the longest one, ticks spent drifting and boosting, and charges
of turbo fired.

The drifting style also fires the turbo its drifts fill: with a whole charge, out of a drift and
of any boost, where the centerline turns by less than 0.3 rad at every one of four points over
the next 60 m. On the skyway that is two charges a lap, and it ends the lap with part of a third
it found no room to fire.

In a drift the stick sets the curve the travel follows, as it sets the nose's rotation while the
car grips, on a radius of the same kind, so the one pursuit drives both: full lock for 0.25 rad
between the heading and a point on the centerline ahead. A drift aims 0.3 s ahead rather than
0.5 s, which at drifting speeds cut through the inside of a hairpin, and holds the button only
while the pursuit asks for more than full lock into the drift, since holding costs speed. Coming out
of the turn, the stick straightens, the body comes back into line, and the drift pays its boost.
The shipped-track test requires a boosting lap on every track, faster with the button than without,
and clean but for a graze: a tuning or a track where drifting stops paying fails CI.

`drive_lap` can make the autopilot decide from a car state several ticks old, as a client does
through snapshots and interpolation. A steering controller that works on live state can oscillate
into the walls once its information is late, so the tests check both: every shipped circuit must
have one style that laps it cleanly six ticks late. On the hippodrome, which the game no longer
ships, the autopilot stayed clean up to about 15 ticks (250 ms) of delay and started hitting walls
around 18. The esplanade, with its bottlenecks, left late information less room: six ticks late,
its gripping lap stayed clean (40.8 s), but the drifting one scraped into every bottleneck, 19 ticks
against the walls in a lap. A drift decided on old information runs wider, and a bottleneck is
where that shows. The skyway, 34 m wide and never pinched, is clean six ticks late in both styles:
52.8 s gripping, 46.1 s drifting. Since the bigger boost and the turbo, the drifting lap six ticks
late was 45.1 s with 35 ticks against the walls, three charges of turbo fired at 60 m/s on old
information; the gripping one stayed clean, and from live state the drifting one too. Since v0.1.32
(more grip, a smaller and slower swing) it is 43.2 s with 3 ticks against the walls. Weight makes late information costlier: with the wheel slowed as
well as the rotation (`steering_rate` 10 or 8 rather than 14), the drifting autopilot six ticks
late swung from wall to wall through the slaloms, 160 ticks against them in a lap.

That margin also turned out to be a latency detector. The first drivable client displayed the race
770 ms late because of a time-origin bug, and the autopilot, fine in every test, crashed on screen.
A player would have felt the same delay without being able to name it.


### The late drifting lap

`shipped_tracks_are_drivable` drives every shipped track live and six ticks late, gripping and
drifting. Since v0.1.59 the drifting lap six ticks late must get round but may fall; every other
lap must not. That lap is chaotic on the Odyssey: driving on what it saw a tenth of a second ago,
the autopilot sometimes reaches a gap's lip with a drift still under way (it starts straightening
90 m before, `GAP_STRAIGHT`, or breaks into one by turning hard on late information), leaves the
road at an angle, and the drift held through the air carries it past the far edge. Whether it does
on a given lap depends on the last bits of the arithmetic: measured on 2026-11-17 over twelve
copies of the shipped car whose `top_speed` differed by a millionth or two, v0.1.55 fell in one
and v0.1.57 in three at six ticks late, and most of them at eight. The test runner's math library
gives other bits than a desktop's from the first tick, so CI failed at v0.1.54 and v0.1.57 while
both passed locally. Steering more gently near a gap, or straightening from 140 or 200 m, moved
the falls from one delay to another without removing them. Gripping late never fell, so a client
always has a clean way round, which is what the test still demands; a drifting autopilot that
copes with late information is work of its own.

Since v0.1.61 the autopilot is much less often caught out. Every fall measured had taken off
drifting, its travel 10 to 40 degrees off the road: within `GAP_STRAIGHT` of a lip it centered
the stick, and a centered drift runs straight on at the angle it had. It now steers a drift there
with its usual pursuit, never into the drift, so the body still comes back into line and the drift
ends, but against it, which turns the travel back toward the road; and it starts straightening
150 m before the lip instead of 90, a drift begun just short of 90 m not being over by the lip at
top speed. Over the same twelve copies of the car, the drifting lap fell 3 times six ticks late,
2 at seven and 11 at eight; now 0, 2 and 2, and once in 40 copies six ticks late. The live laps
are unchanged (the Odyssey drifting in 81.2 s). Steering more gently near a gap while gripping,
and letting a drift held through the air be steered like a gripping car, were tried and helped
nothing. The test still lets the late drifting lap fall: rarer is not never.

### Personalities

Since v0.1.43 (2026-11-13, the user's word "Ajoute de la variance dans les bots, car sur la video,
ca donne pas envie ils se suivent tous"), every autopilot car drives with a `Personality` of its
own, drawn from its car number (`Personality::of`, a hash, so the same car drives the same way on
the server and on a client's screen): where its line runs across the road, as a share of the room
between the walls less 4.5 m (centered anywhere within 40% of it either side), a weave of 8 to 28%
of it either side of that, 220 to 520 m long, how far ahead it looks (0.85 to 1.2 of the neutral
driver), how sharp a turn must be for it to drift (0.75 to 1.35), and how straight the road must be
for it to fire its turbo (0.8 to 1.6). The cars that have finished a race and are driving
themselves home, and a client's `--autopilot`, spread out across the road instead of following
each other down the middle, and take the speed pads or miss them.

The neutral driver, `Personality::default()`, still follows the centerline: it is what the tests
measure circuits with, and it misses every pad of the skyway, which all stand off the middle, so
the laps the tests require are the ones they were. Eight personalities on the skyway, drifting from
live state: laps of 28.1 to 35.0 s (29.2 neutral), at most 12 ticks against a wall; gripping six
ticks late, 32.3 to 36.1 s. A wider range of lines (55%, weaves to 40%) put the widest drivers on
the walls for 28 ticks a lap.

## Tests

- Geometry: circuits close, have the expected length, turn by their angles to within a millimeter,
  and projections find the right distance and side; a road running over itself is found.
- Car: acceleration toward top speed, coasting to a stop, steering direction, turning on the very
  tick the stick moves, gently, then a little harder every tick after, turning away from a
  wall while stopped against it, walls holding, a banked turn pulling a standing car to its inside,
  a climb slowing the car and a dive speeding it up, input quantization, tuning validation.
- Weight: the rotation starting on the very tick and changing by no more than `yaw_acceleration`,
  and a heavy car carrying on round further than a light one once the stick lets go; a dive
  carrying the car past top speed, and a boost's excess fading by the same share every second; a
  blow against a wall costing more than four times a graze.
- Drift: a press of the button starts one at once toward the stick, but not with the stick
  centered nor too slow; turning hard starts one without the button and gentle steering does not,
  toward the side the car came round; the body swings most of the way across in a third of a
  second, further with the stick further into the drift; the nose turns without jerking, its
  rotation changing little from one tick to the next into a drift, easing the stick and
  straightening; the car travels the curve the stick asks
  for without running wide; a drift keeps its speed, and only the button brakes it, harder the
  longer it is held; straightening ends it and pays out, unless the button is held; the button
  held with the stick against the drift carries it over to the other side with its charge; a
  boost pushes hard even at top speed; a short drift gives nothing; one into a wall is lost, the
  body settles back and the held button starts nothing; a press made a tenth of a second before
  the stick turns still starts a drift and one made 0.4 s before does not; a graze keeps the
  drift and charges nothing, a hit loses it.
- Turbo: nothing to fire on an empty meter; four seconds of drift at full lock fill more than one
  charge, and the meter stops at three; a press spends one charge, a held button no more, and the
  car goes faster than any boost takes it, up to the turbo's top speed and no further.
- Walls: a wall turns the nose of a car that hits it at a shallow angle along itself, which keeps
  it more than 3 m/s faster two seconds later than a car left with its nose in.
- Start: grades follow the distance to the start either way, from the press that counts (held
  through the start, pressed again late, or never pressed).
- Autopilot: a full lap of an oval without touching the walls, from live state and with 3, 6 and 9
  ticks of delay, and of a banked oval; drifting laps that drift and boost.
- Banking: the parabolic cross-section, a slope matching the height change, the smooth rise along
  transitions, flat surfaces on flat tracks.
- Relief: the road passes through every height with a grade that never jumps, and across the start
  line too; the slope along the road matches the height change, in a turn and along a transition,
  and climbs more steeply on the inside of a turn; a single height lifts the whole road; heights out
  of order, off the lap or too steep are refused.

## Determinism

The simulation uses `f32` and trigonometry from the platform's math library, which is not
guaranteed to give identical last bits on every platform (native versus wasm, for instance). The
server is the authority, so a client that drifts by a few bits is corrected by the next update.
If exact replay across platforms ever matters, `glam` can be switched to its `libm` backend.
