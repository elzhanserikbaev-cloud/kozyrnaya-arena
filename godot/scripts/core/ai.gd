class_name Ai
extends RefCounted
## Соперник — aiArrange / aiTurn / aiMagic / aiCast из web/index.html v1.4.0, те же решения и тот же порядок случайных чисел.

const D = preload("res://scripts/core/data.gd")

## Целевой уровень по раунду (aiTurn).
const LEVEL_TARGET: Array = [0, 1, 2, 3, 3, 4, 4, 5, 5, 5, 6, 6, 6, 7, 7, 7, 8]

## Сочетания из arr по k в лексикографическом порядке (генератор combos в JS).
static func combos(arr: Array, k: int) -> Array:
	var out: Array = []
	_combos_rec(arr, k, 0, [], out)
	return out

static func _combos_rec(arr: Array, k: int, start: int, acc: Array, out: Array) -> void:
	if acc.size() == k:
		out.append(acc.duplicate())
		return
	for i in range(start, arr.size()):
		acc.append(arr[i])
		_combos_rec(arr, k, i + 1, acc, out)
		acc.pop_back()

static func _uid_in(u: Dictionary, lst: Array) -> bool:
	for x: Dictionary in lst:
		if int(x["uid"]) == int(u["uid"]):
			return true
	return false

## Оценка набора героев для поля: сила × бонус руки × союзы стихий и классов.
static func set_score(st: Array, side: Dictionary) -> float:
	var ti: Dictionary = Rules.team_info(st, Rules.augs_of(side))
	var H: Dictionary = D.HANDS[ti["hand"]]
	var sum: float = 0.0
	for u: Dictionary in st:
		sum += Rules.power(u)
	var sc: float = sum * (1.0 + (float(H["atk"]) + float(H["hp"])) / 2.0 + float(H["mana"]) * 0.15)
	var lv: Dictionary = ti["tl"]["lv"]
	for s: String in lv:
		sc *= 1.0 + float(lv[s]) * 0.06
	var clv: Dictionary = ti["cl"]["lv"]   # 2.8.0: союзы классов (в классике всегда 0)
	for c: String in clv:
		if int(clv[c]) > 0:
			sc *= 1.0 + float(clv[c]) * 0.04 * float(ti["cl"]["n"][c]) / 2.0
	return sc

## Расставить стол: лучший набор по силе × бонус руки × союзы, танки в центр, лишнее на скамью/продажу, кормление ★★.
static func arrange(side: Dictionary) -> void:
	var all: Array = Rules.ssort(Rules.all_units(side), func(a: Dictionary, b: Dictionary) -> float: return Rules.power(b) - Rules.power(a))
	var cap: int = Rules.cap_of(int(side["level"]))
	var k: int = mini(cap, all.size())
	var cand: Array = all.slice(0, mini(all.size(), cap + 3))
	var best: Array = all.slice(0, k)
	if Rules.legend_count(best) > Rules.LEGEND_BOARD_MAX:
		# дополнения: на поле не больше одной легенды — по умолчанию берём сильнейших без лишних легенд
		best = []
		for u: Dictionary in all:
			if best.size() < k and (not Rules.is_legend(u) or Rules.legend_count(best) < Rules.LEGEND_BOARD_MAX):
				best.append(u)
	var best_score: float = -1.0
	for st: Array in combos(cand, k):
		if Rules.legend_count(st) > Rules.LEGEND_BOARD_MAX:
			continue
		var sc: float = set_score(st, side)
		if sc > best_score:
			best_score = sc
			best = st
	var rest: Array = []
	for u: Dictionary in all:
		if not _uid_in(u, best):
			rest.append(u)
	var board: Array = []
	board.resize(5)
	var bench: Array = []
	bench.resize(D.BENCH_SIZE)
	side["board"] = board
	side["bench"] = bench
	var tanky: Array = Rules.ssort(best, func(a: Dictionary, b: Dictionary) -> float: return float(int(Rules.stats(b)["hp"]) - int(Rules.stats(a)["hp"])))
	var lanes: Array = [2, 1, 3, 0, 4]
	for i in tanky.size():
		board[lanes[i]] = tanky[i]
	for i in rest.size():
		if i < D.BENCH_SIZE:
			bench[i] = rest[i]
		else:
			side["gold"] = int(side["gold"]) + Rules.sell_value(rest[i])
	for i in D.BENCH_SIZE:
		var food: Variant = bench[i]
		if food == null or int(food["star"]) < 2:
			continue
		var fs: String = D.HEROES[food["id"]]["s"]
		var fp: float = Rules.power(food)
		var cands: Array = []
		for u: Variant in board:
			if u != null and D.HEROES[u["id"]]["s"] == fs and int(Rules.fed_of(u).get("n", 0)) < D.FEED_MAX and Rules.power(u) > fp * 1.2:
				cands.append(u)
		cands = Rules.ssort(cands, func(a: Dictionary, b: Dictionary) -> float: return Rules.power(b) - Rules.power(a))
		if cands.is_empty():
			continue
		var tgt: Dictionary = cands[0]
		var b: Dictionary = Rules.stats({"id": food["id"], "star": food["star"]})
		if not Rules.has_fed(tgt):
			tgt["fed"] = {"atk": 0, "hp": 0, "n": 0}
		var fd: Dictionary = tgt["fed"]
		fd["atk"] = int(fd["atk"]) + D.r(float(b["atk"]) * D.FEED_PCT)
		fd["hp"] = int(fd["hp"]) + D.r(float(b["hp"]) * D.FEED_PCT)
		fd["n"] = int(fd["n"]) + 1
		bench[i] = null

## «Шулер» подглядывает (2.9.2): к началу боя поле игрока уже известно — перебирает лучшие наборы
## и места на линии, прогоняет пробные бои и ставит расстановку, которая чаще побеждает.
static func counter_arrange(side: Dictionary, foe_board: Array, foe_augs: Array, round_n: int) -> void:
	var by_power: Callable = func(a: Dictionary, b: Dictionary) -> float: return Rules.power(b) - Rules.power(a)
	var by_hp: Callable = func(a: Dictionary, b: Dictionary) -> float: return float(int(Rules.stats(b)["hp"]) - int(Rules.stats(a)["hp"]))
	var all: Array = []
	for u: Variant in side["board"]:
		if u != null:
			all.append(u)
	var k: int = all.size()
	if k == 0:
		return
	for u: Variant in side["bench"]:
		if u != null:
			all.append(u)
	all = Rules.ssort(all, by_power)
	var cand: Array = all.slice(0, mini(all.size(), k + 3))
	var sets: Array = []
	for st: Array in combos(cand, k):
		if Rules.legend_count(st) <= Rules.LEGEND_BOARD_MAX:
			sets.append([set_score(st, side), st])
	sets.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) > float(b[0]))
	sets = sets.slice(0, SHARK_SETS)
	var r: Rng = Rng.new(round_n * 7907 + 17)
	var uid0: int = Rules.next_uid_value
	var info_home: Dictionary = {"name": "", "augs": foe_augs}
	var info_away: Dictionary = {"name": "", "ai": true, "hand": (side["hand"] as Array).duplicate(), "augs": Rules.augs_of(side), "edge": edge_of("shark")}
	var best_lanes: Array = (side["board"] as Array).duplicate()
	var best_val: float = -INF
	for s: Array in sets:
		var tanky: Array = Rules.ssort(s[1], by_hp)
		for j in SHARK_ORDERS:
			var lanes_order: Array = [2, 1, 3, 0, 4]
			if j > 0:
				for i in range(4, 0, -1):
					var w: int = mini(i, int(r.next() * float(i + 1)))
					var tmp: int = lanes_order[i]
					lanes_order[i] = lanes_order[w]
					lanes_order[w] = tmp
			var lanes: Array = []
			lanes.resize(5)
			for i in tanky.size():
				lanes[lanes_order[i]] = tanky[i]
			var val: float = 0.0
			for t in SHARK_TRIES:
				var b: Battle = Battle.new(foe_board, lanes, info_home, info_away.duplicate(true), round_n * 101 + t * 7919, round_n)
				b.run_to_end()
				var res: Dictionary = b.result()
				if res["outcome"] == "away":
					val += 100.0 + float(res["score_away"])
				elif res["outcome"] == "home":
					val -= 100.0 + float(res["score_home"])
			if val > best_val:
				best_val = val
				best_lanes = lanes
	Rules.next_uid_value = uid0
	var rest: Array = []
	for u: Dictionary in all:
		if not _uid_in(u, best_lanes.filter(func(x: Variant) -> bool: return x != null)):
			rest.append(u)
	var bench: Array = []
	bench.resize(D.BENCH_SIZE)
	for i in mini(rest.size(), D.BENCH_SIZE):
		bench[i] = rest[i]
	side["board"] = best_lanes
	side["bench"] = bench

## «Крапленые карты»: скрытая прибавка к ОЗ и атаке героев Шулера в бою (static — тесты подбирают значение).
static var shark_edge: float = 0.05

static func edge_of(diff: String) -> float:
	return shark_edge if diff == "shark" else 0.0

## Сколько вариантов перебирает «Шулер»: лучших наборов × мест на линии × пробных боёв.
const SHARK_SETS := 4
const SHARK_ORDERS := 8
const SHARK_TRIES := 3

static func _shop_once(side: Dictionary, rng: Rng, smart: bool = false) -> void:
	# «Шулер» (2.8.0): знает, каких карт не хватает до стрита/флеша/фулл-хауса, и берёт их в первую очередь
	var draws: Array = Rules.draw_ids(side, D.ODDS[int(side["level"])]) if smart else []
	var offer: Array = Rules.roll_shop(int(side["level"]), side, rng)
	if smart:
		# крапленая колода (2.9.2): Шулер видит две витрины сразу
		offer.append_array(Rules.roll_shop(int(side["level"]), side, rng))
		offer = Rules.ssort(offer, func(a: String, b: String) -> float: return float((1 if draws.has(b) else 0) - (1 if draws.has(a) else 0)))
	for id: String in offer:
		var d: Dictionary = D.HEROES[id]
		var cost: int = d["c"]
		if int(side["gold"]) < cost:
			continue
		var all: Array = Rules.all_units(side)
		var owned: int = 0
		for u: Dictionary in all:
			if u["id"] == id and int(u["star"]) < 3:
				owned += 1
		var want: bool = owned > 0 or all.size() < Rules.cap_of(int(side["level"])) + 2 or cost >= mini(5, int(side["level"]) - 1) or draws.has(id)
		if not want:
			continue
		var res: Dictionary = Rules.gain_unit(side, Rules.new_unit(id))
		if not res["ok"]:
			var bench: Array = side["bench"]
			var w: int = -1
			for i in bench.size():
				var u: Variant = bench[i]
				if u != null and (w < 0 or Rules.power(u) < Rules.power(bench[w])):
					w = i
			if w < 0 or Rules.power(bench[w]) >= Rules.power({"id": id, "star": 1}):
				continue
			side["gold"] = int(side["gold"]) + Rules.sell_value(bench[w])
			bench[w] = null
			res = Rules.gain_unit(side, Rules.new_unit(id))
		if res["ok"]:
			side["gold"] = int(side["gold"]) - cost

## Ход соперника в магазине: опыт до целевого уровня, покупки, обновления, расстановка, магия.
static func take_turn(side: Dictionary, round_n: int, diff: String, rng: Rng) -> void:
	var target: int = LEVEL_TARGET[mini(round_n + (1 if diff == "shark" else 0), 16)]
	while int(side["level"]) < target and int(side["level"]) < 8 and int(side["gold"]) >= 4:
		side["gold"] = int(side["gold"]) - 4
		Rules.add_xp(side, 4)
	var smart: bool = diff == "shark"
	_shop_once(side, rng, smart)
	var keep: int = 10 if smart else (14 if diff == "hard" else (20 if round_n >= 10 else 30))
	var rolls: int = 0
	if diff != "easy":
		while int(side["gold"]) >= keep + 2 and rolls < (12 if smart else 8):
			side["gold"] = int(side["gold"]) - 2
			rolls += 1
			_shop_once(side, rng, smart)
	arrange(side)
	magic(side, round_n, diff, rng)

## Покупка магии: усиление сильнейшему герою или заклинание в руку (до 2).
static func magic(side: Dictionary, round_n: int, diff: String, rng: Rng) -> void:
	if round_n < 2 or (diff == "easy" and round_n % 2 == 1):
		return
	var picks: Array = [Rules.roll_magic(rng), Rules.roll_magic(rng)]
	for k: String in picks:
		var M: Dictionary = D.MAGIC[k]
		if int(side["gold"]) < int(M["c"]) + (0 if round_n < 6 or diff == "shark" else 8):
			continue
		var hand: Array = side["hand"]
		if M["k"] == "spell" and hand.size() >= 2:
			continue
		if M["k"] == "item":
			var cands: Array = []
			for u: Variant in side["board"]:
				if u != null and Rules.items_of(u).size() < 2:
					cands.append(u)
			cands = Rules.ssort(cands, func(a: Dictionary, b: Dictionary) -> float: return Rules.power(b) - Rules.power(a))
			if cands.is_empty():
				continue
			var tgt: Dictionary = cands[0]
			if not tgt.get("items") is Array:
				tgt["items"] = []
			(tgt["items"] as Array).append(k)
		else:
			hand.append(k)
		side["gold"] = int(side["gold"]) - int(M["c"])
		if diff != "shark":
			break

## Порядок предпочтения аугментов у ИИ (больше — лучше).
const AUG_PREF: Dictionary = {"marked": 80, "glass": 70, "eagle": 62, "warding": 60, "focus": 58, "bloodpact": 55, "elements": 50,
	"mentor": 48, "vanguard": 46, "patron": 44, "scholar": 40, "grimoire": 38, "lucky": 30, "second_wind": 25}

## Дополнения: какую из наград (Match.pending_reward) взять. Возвращает индекс оффера.
## Легенда — если на поле ещё нет легенды; герой ★★ — если есть место (или он сольётся); иначе золото/магия.
static func choose_reward(side: Dictionary, offers: Array) -> int:
	var best: int = 0
	var best_sc: float = -1.0
	var bench_free: bool = (side["bench"] as Array).has(null)
	var hand_n: int = (side["hand"] as Array).size()
	for i in offers.size():
		var o: Dictionary = offers[i]
		var sc: float = 0.0
		match str(o.get("type", "")):
			"legend":
				sc = (100.0 if Rules.legend_count(Rules.all_units(side)) == 0 else 15.0) if bench_free else 5.0
			"hero":
				var same: int = 0
				for u: Dictionary in Rules.all_units(side):
					if u["id"] == o["id"] and int(u["star"]) == int(o.get("star", 2)):
						same += 1
				sc = ((60.0 if int(o.get("star", 2)) >= 2 else 35.0) + 25.0 * same) if (bench_free or same >= 2) else 8.0
			"gold":
				sc = 45.0 if int(side["gold"]) < 20 else 30.0
			"xp":
				sc = 38.0 if int(side["level"]) < 8 else 0.0
			"magic":
				sc = 40.0 if hand_n <= 3 else 12.0
			"aug":
				sc = float(AUG_PREF.get(str(o.get("key", "")), 10))
				if str(o.get("key", "")) == "second_wind" and int(side["hp"]) < 50:
					sc = 90.0
		if sc > best_sc:
			best_sc = sc
			best = i
	return best

## Идёт ли соперник ва-банк (fight() в JS): когда отстаёт больше чем на 15 ОЗ, с шансом 60%, раз в 3 раунда.
## Случайное число берётся только если остальные условия выполнены (как && в JS).
static func wants_allin(side: Dictionary, opp_hp: int, round_n: int, rng: Rng) -> bool:
	return int(side.get("allin_cd", 0)) <= round_n and int(side["hp"]) + 15 < opp_hp and rng.next() < 0.6

## Цель для заклинания ИИ в бою (aiCast): allies/foes — живые бойцы Battle. null — цель не нужна или её нет.
static func battle_spell_choice(key: String, allies: Array, foes: Array) -> Variant:
	var M: Dictionary = D.MAGIC[key]
	var by_ratio: Callable = func(a: Dictionary, b: Dictionary) -> float:
		return float(a["hp"]) / float(a["max_hp"]) - float(b["hp"]) / float(b["max_hp"])
	var by_atk: Callable = func(a: Dictionary, b: Dictionary) -> float: return float(int(b["atk"]) - int(a["atk"]))
	var lst: Array = []
	if key == "guillotine":
		lst = Rules.ssort(foes, by_ratio)
	elif M["t"] == "foe":
		lst = Rules.ssort(foes, by_atk)
	elif M["t"] == "ally":
		if key == "surge":
			lst = Rules.ssort(allies.filter(func(c: Dictionary) -> bool: return int(c["mana"]) < int(c["mm"])), by_atk)
		else:
			lst = Rules.ssort(allies, by_ratio)
	else:
		return null
	return lst[0] if lst.size() > 0 else null
