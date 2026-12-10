extends SceneTree
## Сила соперника против авто-игрока:
##   Godot --headless --path godot -s tests/shark_sim.gd -- --games=200 --vs=shark --as=hard
## --as — как играет «игрок» (normal | hard | shark), --vs — сложность соперника.

func _init() -> void:
	var games: int = 200
	var vs: String = "shark"
	var as_d: String = "hard"
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--games="): games = int(a.substr(8))
		if a.begins_with("--vs="): vs = a.substr(5)
		if a.begins_with("--as="): as_d = a.substr(5)
		if a.begins_with("--edge="): Ai.shark_edge = float(a.substr(7))
	var wins: int = 0
	var draws: int = 0
	var rounds: int = 0
	var t0: int = Time.get_ticks_msec()
	for sd in range(1, games + 1):
		var m: Match = Match.new(sd * 7919 + 13, true)
		m.auto_player = true
		m.auto_diff = as_d
		m.new_game(vs)
		while true:
			var b: Battle = m.start_battle()
			b.run_to_end()
			m.finish_battle(b.result())
			if not m.pending_reward.is_empty():
				m.choose_reward(Ai.choose_reward(m.p, m.pending_reward))
			if m.phase == "over" or m.round_n >= 60:
				break
			m.next_round()
			if not m.pending_reward.is_empty():
				m.choose_reward(Ai.choose_reward(m.p, m.pending_reward))
		rounds += m.round_n
		if int(m.p["hp"]) > int(m.ai["hp"]): wins += 1
		elif int(m.p["hp"]) == int(m.ai["hp"]): draws += 1
	print("SHARKSIM edge=" + str(Ai.shark_edge) + " vs=%s as=%s games=%d player_win=%.1f%% draws=%d avg_rounds=%.1f ms/game=%d" % [vs, as_d, games, 100.0 * wins / games, draws, float(rounds) / games, (Time.get_ticks_msec() - t0) / games])
	quit(0)
