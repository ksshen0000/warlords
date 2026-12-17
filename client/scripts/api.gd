extends Node
## HTTP client for the Python simulation server (python -m warlords.server).
## Requests are queued so player actions never collide with time steps;
## the (large, one-off) map download uses its own channel.

signal response(kind: String, data: Dictionary)
signal failed(kind: String, message: String)

var base_url := "http://127.0.0.1:8765"
var busy := false
var _http: HTTPRequest
var _map_http: HTTPRequest
var _kind := ""
var _queue: Array = []   # [kind, path, method, body]
var prof := {}           # --prof: timing of the last request (ms): net, parse
var _sent_at := 0
var _decoder := Thread.new()


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.timeout = 300.0
	# read a whole state reply in one frame (the default 64 KB chunk spreads it over several frames)
	_http.download_chunk_size = 4 * 1024 * 1024
	_http.use_threads = true        # poll the connection on a thread instead of one stage per frame
	add_child(_http)
	_http.request_completed.connect(_on_done)
	_map_http = HTTPRequest.new()
	_map_http.timeout = 60.0
	_map_http.download_chunk_size = 4 * 1024 * 1024
	add_child(_map_http)
	_map_http.request_completed.connect(_on_map_done)


func get_map(replace := false) -> void:
	if not replace and _map_http.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
		return
	_map_http.cancel_request()
	_map_http.request(base_url + "/map")


func get_state() -> void:
	_enqueue("state", "/state", HTTPClient.METHOD_GET, {})


func step(hours: int) -> bool:
	# time steps are dropped (not queued) while anything else is in flight
	if busy or not _queue.is_empty():
		return false
	_enqueue("step", "/step", HTTPClient.METHOD_POST, {"hours": hours, "march": true})
	return true


func reset(seed: int, tier: int) -> void:
	_queue.clear()
	_enqueue("reset", "/reset", HTTPClient.METHOD_POST, {"seed": seed, "tier": tier})


func set_tier(tier: int) -> void:
	_enqueue("config", "/config", HTTPClient.METHOD_POST, {"tier": tier})


func reload_rules() -> void:
	_enqueue("reload", "/reload", HTTPClient.METHOD_POST, {})


func list_saves() -> void:
	_enqueue("saves", "/saves", HTTPClient.METHOD_GET, {})


func save_game(slot: String) -> void:
	_enqueue("save", "/save", HTTPClient.METHOD_POST, {"slot": slot})


func load_game(slot: String) -> void:
	_enqueue("load", "/load", HTTPClient.METHOD_POST, {"slot": slot})


func move(target: Dictionary) -> void:
	# Only the latest destination matters until a move is sent. Never skip
	# across a save, menu action or another command with side effects.
	if not _queue.is_empty() and _queue.back()[0] == "move":
		_queue.pop_back()
	var body := target.duplicate()
	body["compact"] = true
	_enqueue("move", "/player/move", HTTPClient.METHOD_POST, body)


func move_pending() -> bool:
	return (busy and _kind == "move") or _queue.any(func(job): return job[0] == "move")


func act(action: String, data: Dictionary = {}) -> void:
	var body := data.duplicate()
	body["action"] = action
	_enqueue("act", "/player/act", HTTPClient.METHOD_POST, body)


func battle(result: Dictionary) -> void:
	_enqueue("battle", "/player/battle", HTTPClient.METHOD_POST, result)


func talk(hero: String, text: String) -> void:
	_enqueue("talk", "/player/talk", HTTPClient.METHOD_POST, {"hero": hero, "text": text})


func pending() -> bool:
	return busy or not _queue.is_empty()


func _enqueue(kind: String, path: String, method: int, body: Dictionary) -> void:
	_queue.append([kind, path, method, body])
	_pump()


func _pump() -> void:
	if busy or _queue.is_empty():
		return
	var job: Array = _queue.pop_front()
	busy = true
	_kind = job[0]
	var headers := PackedStringArray(["Content-Type: application/json"])
	var payload := JSON.stringify(job[3]) if job[2] == HTTPClient.METHOD_POST else ""
	_sent_at = Time.get_ticks_usec()
	var err := _http.request(base_url + job[1], headers, job[2], payload)
	if err != OK:
		busy = false
		failed.emit.call_deferred(job[0], "请求失败（错误码 %d）" % err)
		_pump.call_deferred()


func _parse(result: int, code: int, body: PackedByteArray, kind: String) -> Variant:
	if result != HTTPRequest.RESULT_SUCCESS:
		failed.emit.call_deferred(kind, "无法连接模拟服务器")
		return null
	var data = JSON.parse_string(body.get_string_from_utf8())
	if typeof(data) != TYPE_DICTIONARY:
		failed.emit.call_deferred(kind, "服务器响应格式错误")
		return null
	if code != 200:
		failed.emit.call_deferred(kind, str(data.get("error", "HTTP %d" % code)))
		return null
	return data


# Keep requests serial until the decoded snapshot reaches the main thread.
# The worker only touches its byte buffer and the new JSON value.
static func _decode(body: PackedByteArray, started: int) -> Array:
	var data = JSON.parse_string(body.get_string_from_utf8())
	return [data, started, Time.get_ticks_usec(), body.size()]


func _on_done(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	var t0 := Time.get_ticks_usec()
	if result == HTTPRequest.RESULT_SUCCESS and code == 200 and body.size() >= 65536:
		if _decoder.start(_decode.bind(body, t0)) == OK:
			return
	var data = _parse(result, code, body, _kind)
	_finish(data, t0, Time.get_ticks_usec(), body.size())


func _process(_delta: float) -> void:
	if _decoder.is_started() and not _decoder.is_alive():
		var decoded: Array = _decoder.wait_to_finish()
		if not decoded[0] is Dictionary:
			failed.emit.call_deferred(_kind, "服务器响应格式错误")
			decoded[0] = null
		_finish(decoded[0], decoded[1], decoded[2], decoded[3])


func _exit_tree() -> void:
	if _decoder.is_started():
		_decoder.wait_to_finish()


func _finish(data: Variant, started: int, ended: int, bytes: int) -> void:
	busy = false
	prof = {"net": (started - _sent_at) / 1000.0, "parse": (ended - started) / 1000.0, "bytes": bytes}
	if data != null:
		response.emit.call_deferred(_kind, data)
	_pump.call_deferred()


func _on_map_done(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	var data = _parse(result, code, body, "map")
	if data != null:
		response.emit.call_deferred("map", data)
