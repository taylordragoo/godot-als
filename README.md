# Godot ALS

Godot ALS is a GDScript port of [ALS-Refactored](https://github.com/Sixze/ALS-Refactored). One character controller drives the player and the playground bots. A character can switch from carrying a box to aiming a pistol mid-stride because the gait and foot-contact phase are shared across overlays.

![The unarmed Godot ALS character standing in the playground](.github/images/playground.png)

## Try the playground

Open `project.godot` in Godot 4.8 (tested with 4.8 RC2) and press **F5**. Walk, jog, or sprint across slopes, mantle a ledge, and try a high fall for a landing roll or Jolt ragdoll recovery. The blue **AI Example** area has seven bots using the same animation system.

| Action | Keyboard and mouse |
| --- | --- |
| Move / walk / sprint | WASD / hold Ctrl / hold Shift |
| Change overlay | Hold Tab, scroll or use the up/down arrows, then release Tab |
| Aim or raise a prop | Hold right mouse |
| Swap camera shoulder | Q |
| Toggle crouch | C |
| Jump or mantle | Space |

## Debug visualizers

The playground opens with the controls and debug shortcuts in the upper right. Press **F1** to collapse or expand that table, or **Z** or **View** to toggle quarter-speed playback. Press **R** or **Start** to respawn. Tap **X** on keyboard or Xbox to enter ragdoll. Tap it again to get up from the ground or resume falling in midair. A hard landing can also trigger ragdoll. Press **X** to recover from it.

**Shift+0** toggles the debug display for the player. A green box identifies the target even when no categories are selected. The number row and numeric keypad both work. **Shift+1** through **Shift+8** toggle categories individually. Their readouts can appear together while the controls panel is collapsed.

| Shortcut | Live view |
| --- | --- |
| Shift+1 | Sorted, evaluated character animation curves. Brighter values have more weight. |
| Shift+2 | View and locomotion modes, desired and actual rotation, stance and gait, overlay and locomotion action. |
| Shift+3 | Collision capsule, view cone, input direction, velocity and target-facing arrows, with matching values. |
| Shift+4 | Ground prediction capsule sweep during descent. Authored footstep events leave a surface trace, hit point and contact axes for ten seconds. |
| Shift+5 | Forward capsule sweep (5 seconds) and downward sphere sweep (7.5 seconds). A red capsule marks blocked landing space and an orange capsule marks a blocked pull-up. Failed airborne checks last one frame. |
| Shift+6 | Current camera offsets (cm) and lag values (seconds), shown in ALS camera-axis order. |
| Shift+7 | Target, lagged and final pivot spheres in green, orange and cyan, with coordinates, field of view and shoulder side. |
| Shift+8 | Camera sphere sweep from its final origin, red on a blocking sweep hit and green otherwise. A cyan line shows an initial-overlap adjustment for five seconds. |

The readouts use the Godot animation graph and physics queries.

## Use the addon in your project

1. Copy `addons/godot_als/` into your project's `addons/` directory, preserving the folder name. Enable **Godot ALS** under **Project Settings → Plugins** to register its input actions.
2. Select **Jolt Physics** as the 3D physics engine and enable physics interpolation to match the playground settings.
3. Instance [player.tscn](addons/godot_als/player/player.tscn) above a floor with collision. The scene includes the animated character, input controller, overlay menu, and shoulder camera. For an NPC, place [bot.tscn](addons/godot_als/ai/bot.tscn) on a navigation mesh and choose its gait and overlay in the Inspector.

## How overlays work

An overlay describes what the character is doing with its body while locomotion continues underneath. For example, a pistol can move between relaxed carry, ready, and aim while the legs keep the same strafe cycle. The addon includes Default, Rifle, one- and two-handed Pistol, Torch, Injured, Box, Bow, and Binoculars.

[ALSLocomotion](addons/godot_als/player/locomotion.gd) computes the stride phase, direction weights, crouch blend, and turn pose. The sampled overlay combines a standing or crouched base pose with motion sampled at that same stride phase. Aim pitch selects a pose and aim yaw turns the upper body. Some overlays also adjust the pelvis and legs before foot placement. After foot placement, the overlay applies the upper-body pose and, where needed, aligns the support hand to the prop.

To equip an overlay from your own inventory or interaction code, call `select_overlay()` on the character after it is ready.

```gdscript
func pick_up_box(character: ALSCharacter) -> void:
    character.select_overlay(ALSCharacter.Overlay.BOX)

func put_down_box(character: ALSCharacter) -> void:
    character.select_overlay(ALSCharacter.Overlay.DEFAULT)
```

### Change an upper-body pose

For a first edit, change how the character carries the torch at rest. This exercises one pose while keeping the existing prop, stride motion, and traversal clips available.

1. Duplicate [Torch.res](addons/godot_als/character/overlays/Torch.res) as an editable Godot `AnimationLibrary`. Point the `TORCH` preload in [carry_overlay.gd](addons/godot_als/player/carry_overlay.gd) at your copy.
2. Open the library's `carry_stand` animation. Change the rotation keys on the existing arm tracks, such as `Skeleton3D:upperarm_l` and `Skeleton3D:lowerarm_l`. Keep the track names, types, order, and sample times. The sampler caches track indices and reuses them across clips. Preserve the `Mount` tracks so the torch follows its authored hand offset.
3. Select **Torch** in the playground and stand still to see the edit. Then walk forward, strafe, crouch, and raise the torch. Each exercises a different part of the library.

| To change | Edit in the sampled library |
| --- | --- |
| Relaxed standing or crouched pose | `carry_stand` or `carry_low` |
| Raised standing or crouched pose | `aim_stand` or `aim_low`. Preserve the pitch samples when the pose varies with look angle. |
| Upper-body motion during a stride | Clips such as `carry_walk_f`, `carry_run_l`, and `carry_crouch_b`. These store **deltas** from the reference pose. Author the motion against that pose and align its contacts with the leg cycle. |
| Prop position and orientation | The `Mount` rotation and position tracks. Two-hand carry libraries also use grip tracks to place the supporting hand. |

### Add a selectable overlay

Use the closest shipped overlay as a template. The libraries have a track layout specific to their controller, so retarget custom clips to the ALS skeleton and fit them to that layout before wiring them in. [sampled_overlay.gd](addons/godot_als/player/sampled_overlay.gd) shows how standing, crouching, pitch, stride, and airborne samples are evaluated.

For a carry prop, append an entry to `ALSCharacter.Overlay` in [als_character.gd](addons/godot_als/player/als_character.gd). Add the mesh under `CarryOverlay/Prop` in [als_character.tscn](addons/godot_als/player/als_character.tscn). In [carry_overlay.gd](addons/godot_als/player/carry_overlay.gd), map the entry to its library in `select()`, choose its holding hand, set mesh visibility, and include it in `can_aim` if it has a raised pose. Add the entry and display name at matching positions in [overlay_menu.gd](addons/godot_als/player/overlay_menu.gd).

Rifles and pistols use the same pose and stride sampler. To fit a new model, edit the `Mount` tracks for its offset from the holding hand and the `Grip` tracks for the support hand relative to the prop. Check the fit while aiming, strafing, and swapping shoulders. [Rifle library](addons/godot_als/character/overlays/Rifle.res) · [Two-handed pistol library](addons/godot_als/character/overlays/PistolTwoHanded.res)

For the rifle, `Sight` stores the sight-line motion during an aimed stride. The directional `jump_*` and `fall_*` clips drive its airborne upper body. The rifle controller also sets the Ready hold time and releases the support hand during a mantle. [Rifle controller](addons/godot_als/player/rifle_overlay.gd)

## Credits

Based on **Advanced Locomotion System** and **ALS-Refactored**. Upstream attribution and license text are included in the [addon license](addons/godot_als/LICENSE.md).
