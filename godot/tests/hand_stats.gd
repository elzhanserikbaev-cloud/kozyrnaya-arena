extends SceneTree
## Замер покерных рук (не тест, просто цифры):
##   Godot --headless --path godot -s tests/hand_stats.gd [-- --games=200 --duels=40 --star=1]
## A) партии ИИ против ИИ: как часто собирается каждая рука, как часто она выигрывает бой, лучшая рука за партию;
## B) дуэли равных по цене отрядов: отряд с рукой X против отряда без руки («старшая карта»/«пара»).

const D = preload("res://scripts/core/data.gd")

func _init() -> void:
	var games: int = 200
	var duels: int = 40
	var star: int = 1
	var only: String = ""
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--games="): games = int(a.substr(8))
		if a.begins_with("--duels="): duels = int(a.substr(8))
		if a.begins_with("--star="): star = int(a.substr(7))
		if a.begins_with("--only="): only = a.substr(7)
		if a.begins_with("--dmg="): Rules.DMG_MULT = float(a.substr(6))
		if a.begins_with("--hand="):
			# --hand=flush:0.08:0.08:0
			var v: PackedStringArray = a.substr(7).split(":")
			D.HANDS[v[0]]["atk"] = float(v[1]); D.HANDS[v[0]]["hp"] = float(v[2])
			if v.size() > 3: D.HANDS[v[0]]["mana"] = float(v[3])
	if only == "" or only == "games":
		_games(games)
	if only == "" or only == "duels":
		_duels(duels, star)
	if only == "matrix" or only == "":
		_matrix(duels, star)
	quit(0)

func _games(n: int) -> void:
	var seen: Dictionary = {}
	var won: Dictionary = {}
	var fights: Dictionary = {}
	var best_in_game: Dictionary = {}
	var rounds: int = 0
	var sflush_rounds: Array = []
	for sd in range(1, n + 1):
		var m: Match = Match.new(sd * 104729 + 7, true)
		m.auto_player = true
		m.new_game("normal")
		var best: Dictionary = {"home": "high", "away": "high"}
		while true:
			var mon: bool = m.is_monster_round()
			var b: Battle = m.start_battle()
			if not mon:
				for tag: String in ["home", "away"]:
					var h: String = b.team_hand(tag)
					seen[h] = int(seen.get(h, 0)) + 1
					if D.HAND_ORDER.find(h) > D.HAND_ORDER.find(best[tag]):
						best[tag] = h
					if h == "sflush" or h == "royal":
						sflush_rounds.append(m.round_n)
			b.run_to_end()
			if not mon:
				var hh: String = b.team_hand("home")
				var ha: String = b.team_hand("away")
				var o: String = b.result()["outcome"]
				if hh != ha:
					for pr: Array in [[hh, "home"], [ha, "away"]]:
						fights[pr[0]] = int(fights.get(pr[0], 0)) + 1
						if o == pr[1]:
							won[pr[0]] = int(won.get(pr[0], 0)) + 1
			m.finish_battle(b.result())
			if not m.pending_reward.is_empty():
				m.choose_reward(Ai.choose_reward(m.p, m.pending_reward))
			if m.phase == "over" or m.round_n >= 60:
				break
			m.next_round()
		rounds += m.round_n
		for tag: String in best:
			best_in_game[best[tag]] = int(best_in_game.get(best[tag], 0)) + 1
	var tot: int = 0
	for k: String in seen: tot += int(seen[k])
	print("A) партии ИИ: %d, средняя длина %.1f раунда" % [n, float(rounds) / n])
	print("   рука        | доля боёв | побед в боях с другой рукой | лучшая рука за партию")
	for h: String in D.HAND_ORDER:
		print("   %-11s | %5.1f%%   | %5.1f%% из %-5d               | %5.1f%%" % [h, 100.0 * int(seen.get(h, 0)) / maxi(1, tot),
			100.0 * int(won.get(h, 0)) / maxi(1, int(fights.get(h, 0))), int(fights.get(h, 0)), 100.0 * int(best_in_game.get(h, 0)) / (2.0 * n)])
	print("   стрит-флеш/роял собирался в раундах: %s" % str(sflush_rounds.slice(0, 30)))

## Все 5-сочетания героев магазина, разложенные по руке и общей цене.
func _buckets() -> Dictionary:
	var ids: Array = D.BASE_HEROES.keys()
	var out: Dictionary = {}
	var n: int = ids.size()
	for a in n:
		for b in range(a + 1, n):
			for c in range(b + 1, n):
				for d in range(c + 1, n):
					for e in range(d + 1, n):
						var team: Array = [ids[a], ids[b], ids[c], ids[d], ids[e]]
						var cards: Array = []
						var cost: int = 0
						for id: String in team:
							cards.append({"r": int(D.HEROES[id]["r"]), "s": D.HEROES[id]["s"]})
							cost += int(D.HEROES[id]["c"])
						var h: String = Rules.eval_hand(cards)
						var key: String = "%s:%d" % [h, cost]
						if not out.has(key): out[key] = []
						(out[key] as Array).append(team)
	return out

func _board(team: Array, star: int, uid0: int) -> Array:
	var b: Array = []
	b.resize(5)
	for i in 5:
		b[i] = {"uid": uid0 + i, "id": team[i], "star": star, "items": [], "fed": null}
	return b

func _duels(per: int, star: int) -> void:
	var bk: Dictionary = _buckets()
	var rng := Rng.new(12345)
	print("B) дуэли равных по цене отрядов ★%d: рука X против отряда без руки (старшая карта), %d боёв на руку" % [star, per])
	for h: String in ["pair", "two", "three", "straight", "flush", "full", "sflush"]:
		var w: float = 0.0
		var cnt: int = 0
		var costs: Dictionary = {}
		for i in per * 6:
			if cnt >= per: break
			var cost: int = 6 + int(rng.next() * 12.0)
			var kx: String = "%s:%d" % [h, cost]
			var ky: String = "high:%d" % cost
			if not bk.has(kx) or not bk.has(ky): continue
			var X: Array = bk[kx][int(rng.next() * (bk[kx] as Array).size())]
			var Y: Array = bk[ky][int(rng.next() * (bk[ky] as Array).size())]
			for side in 2:
				var hb: Array = _board(X if side == 0 else Y, star, 1)
				var ab: Array = _board(Y if side == 0 else X, star, 101)
				var bt: Battle = Battle.new(hb, ab, {}, {}, 777 + i * 13 + side, 6)
				bt.run_to_end()
				var o: String = bt.result()["outcome"]
				var mine: String = "home" if side == 0 else "away"
				w += 1.0 if o == mine else (0.5 if o == "draw" else 0.0)
			cnt += 1
			costs[cost] = true
		print("   %-9s: %5.1f%% побед (%d пар, цены %s)" % [h, 100.0 * w / maxf(1.0, 2.0 * cnt), cnt, str(costs.keys())])

## Рука против руки при равной цене отряда: строка — победы руки строки.
func _matrix(per: int, star: int) -> void:
	var bk: Dictionary = _buckets()
	var rng := Rng.new(999)
	var hs: Array = ["high", "pair", "two", "three", "straight", "flush", "full", "sflush"]
	print("C) рука против руки, отряды ★%d равной цены (%% побед строки)" % star)
	var head: String = "             "
	for h: String in hs: head += "%-9s" % h
	print(head)
	for x: String in hs:
		var line: String = "   %-9s " % x
		for y: String in hs:
			if x == y:
				line += "   --    "
				continue
			var w: float = 0.0
			var cnt: int = 0
			for i in per * 8:
				if cnt >= per: break
				var cost: int = 6 + int(rng.next() * 12.0)
				var kx: String = "%s:%d" % [x, cost]
				var ky: String = "%s:%d" % [y, cost]
				if not bk.has(kx) or not bk.has(ky): continue
				var X: Array = bk[kx][int(rng.next() * (bk[kx] as Array).size())]
				var Y: Array = bk[ky][int(rng.next() * (bk[ky] as Array).size())]
				for side in 2:
					var bt: Battle = Battle.new(_board(X if side == 0 else Y, star, 1), _board(Y if side == 0 else X, star, 101), {}, {}, 31 + i * 17 + side, 6)
					bt.run_to_end()
					var o: String = bt.result()["outcome"]
					var mine: String = "home" if side == 0 else "away"
					w += 1.0 if o == mine else (0.5 if o == "draw" else 0.0)
				cnt += 1
			line += ("%5.0f%%   " % (100.0 * w / (2.0 * cnt))) if cnt > 0 else "   n/a   "
		print(line)
