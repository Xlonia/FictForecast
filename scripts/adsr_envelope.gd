class_name AdsrEnvelope
extends Control
## ADSR 包络可视化组件（气候现象实现案 §四；批复：像音源插件的 ADSR UI，单位=天）。
## 只负责显示与拖拽：A/衰减/延音电平/延音时长/释音 五个句柄；
## 数值真值在现象 life 字段（编辑器 spins 与本组件双向同步）。
## 包络纯函数 value_at 供引擎与绘制共用（单一实现）。

signal changed

var attack := 0.5        # 天：到达最大力度
var decay := 1.0         # 天：最大 → 延音电平
var sustain_days := 3.0  # 天：延音时长
var sustain_level := 0.6 # 0..1 延音强度
var release := 2.0       # 天：延音 → 0
var can_edit := true

const HANDLE_R := 7.0
var _drag := -1  # 0=A 1=D 2=S(时长+电平) 3=R
var _drag_start_mouse := Vector2.ZERO
var _drag_start_vals := {}


static func total_days(a: float, d: float, s_days: float, r: float) -> float:
	return maxf(0.1, a + d + s_days + r)


## 包络纯函数：t = 现象出生后已过天数。分段线性（v1）。
static func value_at(t: float, life_days: float, a: float, d: float,
		s_lvl: float, s_days: float, r: float) -> float:
	var sus_start := a
	var dec_end := a + d
	var rel_start := maxf(dec_end + s_days, life_days - r)
	if t <= 0.0:
		return 0.0
	if t < sus_start:
		return clampf(t / maxf(0.01, a), 0.0, 1.0)
	if t < dec_end:
		return lerpf(1.0, clampf(s_lvl, 0.0, 1.0), clampf((t - sus_start) / maxf(0.01, d), 0.0, 1.0))
	if t < rel_start:
		return clampf(s_lvl, 0.0, 1.0)
	if t < maxf(life_days, rel_start + 0.01):
		return lerpf(clampf(s_lvl, 0.0, 1.0), 0.0,
				clampf((t - rel_start) / maxf(0.01, r), 0.0, 1.0))
	return 0.0


func _total() -> float:
	return total_days(attack, decay, sustain_days, release)


func _fx(x: float) -> float:
	return x / _total() * maxf(10.0, size.x - 12.0) + 6.0


func _xf(px: float) -> float:
	return (px - 6.0) / maxf(10.0, size.x - 12.0) * _total()


func _fy(level: float) -> float:
	return size.y - 8.0 - level * (size.y - 20.0)


func _yf(py: float) -> float:
	return clampf((size.y - 8.0 - py) / maxf(1.0, size.y - 20.0), 0.0, 1.0)


func _handles() -> Array:
	return [
		{"x": attack, "y": 1.0},
		{"x": attack + decay, "y": sustain_level},
		{"x": attack + decay + sustain_days, "y": sustain_level},
		{"x": attack + decay + sustain_days + release, "y": 0.0},
	]


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.08, 0.1, 0.14, 0.9), false, 1.0)
	var pts := PackedVector2Array()
	var total := _total()
	var steps := 64
	for k in steps + 1:
		var t := total * k / steps
		var v := value_at(t, total, attack, decay, sustain_level, sustain_days, release)
		pts.append(Vector2(_fx(t), _fy(v)))
	draw_polyline(pts, Color(0.55, 0.85, 0.95), 2.0)
	draw_line(Vector2(_fx(0), _fy(0)), Vector2(_fx(total), _fy(0)), Color(0.3, 0.36, 0.45), 1.0)
	for k in _handles().size():
		var h: Dictionary = _handles()[k]
		var pos := Vector2(_fx(h.x), _fy(h.y))
		draw_circle(pos, HANDLE_R, Color(1.0, 0.72, 0.3) if _drag == k else Color(0.95, 0.97, 1.0))
		draw_arc(pos, HANDLE_R, 0.0, TAU, 24, Color(0.2, 0.24, 0.3), 1.5)
	var tags := ["A", "D", "S", "R"]
	for k in 4:
		var h2: Dictionary = _handles()[k]
		draw_string(ThemeDB.fallback_font, Vector2(_fx(h2.x) - 4.0, _fy(h2.y) - HANDLE_R - 4.0),
				tags[k], HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(0.75, 0.8, 0.88))


func _ready() -> void:
	mouse_filter = MOUSE_FILTER_STOP  # 滚动容器内也要独占鼠标


## 修复（用户报「一点就错位」）：按下只**选中**句柄并记录起始值；移动按**鼠标位移增量**
## 改值（Δ拖拽）——点击不再把句柄瞬移到点击处；错位即消失。
func _gui_input(event: InputEvent) -> void:
	if not can_edit:
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			var best := -1
			var best_d := HANDLE_R + 8.0
			for k in _handles().size():
				var h: Dictionary = _handles()[k]
				var dist: float = Vector2(event.position - Vector2(_fx(h.x), _fy(h.y))).length()
				if dist < best_d:
					best_d = dist
					best = k
			_drag = best
			if best >= 0:
				_drag_start_mouse = event.position
				_drag_start_vals = {"attack": attack, "decay": decay,
						"sustain_level": sustain_level, "sustain_days": sustain_days,
						"release": release}
		else:
			_drag = -1
		accept_event()
		queue_redraw()
	elif event is InputEventMouseMotion and _drag >= 0:
		var dt := _xf(event.position.x) - _xf(_drag_start_mouse.x)
		var dl := _yf(event.position.y) - _yf(_drag_start_mouse.y)
		var s: Dictionary = _drag_start_vals
		var total0 := total_days(float(s.attack), float(s.decay), float(s.sustain_days), float(s.release))
		match _drag:
			0:
				attack = clampf(float(s.attack) + dt, 0.1,
						maxf(0.1, total0 - float(s.decay) - float(s.sustain_days) - float(s.release) - 0.2))
			1:
				decay = clampf(float(s.decay) + dt, 0.1,
						maxf(0.1, total0 - float(s.attack) - float(s.sustain_days) - float(s.release) - 0.2))
				sustain_level = clampf(float(s.sustain_level) + dl, 0.0, 1.0)
			2:
				sustain_days = clampf(float(s.sustain_days) + dt, 0.1,
						maxf(0.1, total0 - float(s.attack) - float(s.decay) - float(s.release) - 0.2))
				sustain_level = clampf(float(s.sustain_level) + dl, 0.0, 1.0)
			3:
				release = clampf(float(s.release) - dt, 0.1,
						maxf(0.1, total0 - float(s.attack) - float(s.decay) - float(s.sustain_days) - 0.2))
		changed.emit()
		accept_event()
		queue_redraw()
