package game

import fa "sol:fixed_dynamic_array"
import fa_iter "sol:fixed_dynamic_array/iter"
import rl "vendor:raylib"

// workaround to keep odin from complaining about an unused import
// without having to disabling the check entirely
// this makes it easier to add and remove logging without having to worry about the import
// every time
import "core:log"
_ :: log


WeaponType :: enum {
	Projectile,
	Zone,
}

Stat :: struct($T: typeid) {
	base:  T,
	value: T,
}

Weapon :: struct {
	type:      WeaponType,
	remaining: u32,
	cooldown:  Stat(f32),
	speed:     Stat(f32),
	area:      Stat(f32),
	damage:    Stat(f32),
}

stat :: proc(base: $T) -> Stat(T) {
	return {base, base}
}

// Converts a cooldown in seconds to a frame count.
// Clamps to at least 1 frame so upgrades can never produce a zero or
// negative cooldown, which would underflow the u32 counters.
cooldown_frames :: proc(cooldown: f32) -> u32 {
	return max(u32(max(cooldown, 0) * f32(FPS)), 1)
}

make_weapon :: proc(weapon: WeaponType) -> Weapon {
	stats := g_conf.balancing.weapon_stats[weapon]
	return Weapon {
		type = weapon,
		remaining = cooldown_frames(stats.cooldown),
		cooldown = stat(stats.cooldown),
		speed = stat(stats.speed),
		area = stat(stats.area),
		damage = stat(stats.damage),
	}
}

handle_weapons :: proc(game: ^StateGame, player: ^Player) {
	for &weapon in slice(&player.weapons) {
		#partial switch weapon.type {
		case .Projectile:
			if weapon.remaining > 0 {
				weapon.remaining -= 1
			}
			if weapon.remaining > 0 {
				continue
			}
			weapon.remaining = cooldown_frames(weapon.cooldown.value)
			enemy := find_nearest_enemy(player)
			if enemy == nil {
				continue
			}

			col, _ := get_collision(&player.entity, enemy)
			pos :=
				player.entity.position +
				col.direction * get_min_size(player.entity.appearance.bbox)
			vel := col.direction * weapon.speed.value * g_conf.physics.units.speed
			size := weapon.area.value * g_conf.physics.units.size
			fa.append(
				&player.projectiles,
				Projectile {
					player,
					weapon.damage.value,
					Entity {
						pos,
						vel,
						{
							rl.BLUE,
							ShadowCircle{size / 2, player.entity.appearance.color},
							CircleCollisionBox{radius = size / 2},
							nil,
						},
						0,
						{},
					},
				},
			)
		case WeaponType.Zone:
			// use a synchronized iterator because hit_enemy may remove
			// the enemy from the array while we are iterating
			it := fa_iter.make_sync_iter(&player.enemies)
			for enemy in fa_iter.next_ref(&it) {
				if enemy.hit_cooldown[weapon.type] > 0 {
					enemy.hit_cooldown[weapon.type] -= 1
					continue
				}
				if enemy_in_range(player, enemy, weapon.area.value * g_conf.physics.units.size) {
					enemy.hit_cooldown[weapon.type] = cooldown_frames(weapon.cooldown.value)
					hit_enemy(game, player, enemy, weapon.damage.value)
					if game.game_over {
						return
					}
				}
			}
		}
	}
}
