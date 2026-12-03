class_name AdsrEnvelope
extends Control
## ADSR 包络可视化组件（批M 批复修正）：**命中城市后**对该城施加的气候变化强度包络。
## A/D/R = 整数小时（绝对时间）；S = 0..256 整数（S÷256 = 延音段相对最大力度的倍乘）；
## 延音段 = 寿命余量（命中后 A+D 起、至 life−R；life_hours 由现象持续时长提供）。
## 包络纯函数直接委托 WeatherEngine.adsr_value（单一实现）；数值真值在现象 life 字段。

signal changed

var life_hours := 96
var attack := 12   # 整数小时：命中 → 最大力度
var decay := 12    # 整数小时：最大 → 延音电平
var sustain := 154 # 0..256 整数：延音强度倍乘（S/256）
var release := 24  # 整数小时：延音电平 → 0（自 life−R 起）
var can_edit := true

const HANDLE_R := 7.0
var _drag := -1  # 0=A末 1=D末 2=R起(延音电平) 3=寿命末(不可拖，仅显示)
var _drag_start_mouse := Vector2.ZERO
var _drag_start_vals := {}


## 包络纯函数（委托引擎实现，t 与各段均为小时）。
static func value_at(t_h: float, life_h: float, a_h: float, d_h: float,
		s_lvl: float, r_h: float) -> float:
	return WeatherEngine.adsr_value(t_h, life_h, a_h, d_h, s_lvl, r_h)


func _total() -> float:
	return maxf(1.0, float(life_hours))


func _fx(x: float) -> float:
	return x / _total() * maxf(10.0, size.x - 12.0) + 6.0


func _xf(px: float) -> float:
	return (px - 6.0) / maxf(10.0, size.x - 12.0) * _total()


func _fy(level: float) -> float:
	return size.y - 8.0 - level * (size.y - 20.0)


func _yf(py: float) -> float:
	return clampf((size.y - 8.0 - py) / maxf(1.0, size.y - 20.0), 0.0, 1.0)


func _handles() -> Array:
	var a := float(attack)
	var de := a + float(decay)
	var rel := maxf(de, _total() - float(release))
	return [
		{"x": a, "y": 1.0},
		{"x": de, "y": float(sustain) / 256.0},
		{"x": rel, "y": float(sustain) / 256.0},
		{"x": _total(), "y": 0.0},
	]


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.08, 0.1, 0.14, 0.9), false, 1.0)
	var pts := PackedVector2Array()
	var steps := 64
	for k in steps + 1:
		var t_h := _total() * k / steps
		var v := value_at(t_h, _total(), float(attack), float(decay),
				float(sustain) / 256.0, float(release))
		pts.append(Vector2(_fx(t_h), _fy(v)))
	draw_polyline(pts, Color(0.55, 0.85, 0.95), 2.0)
	draw_line(Vector2(_fx(0), _fy(0)), Vector2(_fx(_total()), _fy(0)), Color(0.3, 0.36, 0.45), 1.0)
	for k in _handles().size():
		var h: Dictionary = _handles()[k]
		var pos := Vector2(_fx(h.x), _fy(h.y))
		var col := Color(0.6, 0.66, 0.76) if k == 3 else (Color(1.0, 0.72, 0.3) if _drag == k else Color(0.95, 0.97, 1.0))
		draw_circle(pos, HANDLE_R, col)
		draw_arc(pos, HANDLE_R, 0.0, TAU, 24, Color(0.2, 0.24, 0.3), 1.5)
	var tags := ["A", "D", "S", "R"]
	for k in 4:
		var h2: Dictionary = _handles()[k]
		draw_string(ThemeDB.fallback_font, Vector2(_fx(h2.x) - 4.0, _fy(h2.y) - HANDLE_R - 4.0),
				tags[k], HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(0.75, 0.8, 0.88))
	# 刻度（小时）：0 / A+D / life
	draw_string(ThemeDB.fallback_font, Vector2(_fx(0) + 2, size.y - 2.0), "0h",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(0.5, 0.56, 0.66))
	draw_string(ThemeDB.fallback_font, Vector2(_fx(_total()) - 34, size.y - 2.0),
			"%dh" % int(_total()), HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(0.5, 0.56, 0.66))


func _ready() -> void:
	mouse_filter = MOUSE_FILTER_STOP  # 滚动容器内也要独占鼠标


## Δ拖拽（按下只选中句柄并记录起始值；移动按鼠标位移增量改值，整数小时/S 落值）。
func _gui_input(event: InputEvent) -> void:
	if not can_edit:
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			var best := -1
			var best_d := HANDLE_R + 8.0
			for k in 3:  # 句柄 3（寿命末）只显示不可拖
				var h: Dictionary = _handles()[k]
				var dist: float = Vector2(event.position - Vector2(_fx(h.x), _fy(h.y))).length()
				if dist < best_d:
					best_d = dist
					best = k
			_drag = best
			if best >= 0:
				_drag_start_mouse = event.position
				_drag_start_vals = {"attack": float(attack), "decay": float(decay),
						"sustain": float(sustain), "release": float(release)}
		else:
			_drag = -1
		accept_event()
		queue_redraw()
	elif event is InputEventMouseMotion and _drag >= 0:
		var dt := _xf(event.position.x) - _xf(_drag_start_mouse.x)
		var dl := _yf(event.position.y) - _yf(_drag_start_mouse.y)
		var s: Dictionary = _drag_start_vals
		var total := _total()
		match _drag:
			0:
				attack = int(round(clampf(float(s.attack) + dt, 0.0,
						maxf(0.0, total - float(s.decay)))))
			1:
				decay = int(round(clampf(float(s.decay) + dt, 0.0,
						maxf(0.0, total - float(s.attack)))))
				sustain = int(round(clampf(float(s.sustain) + dl * 256.0, 0.0, 256.0)))
			2:
				release = int(round(clampf(float(s.release) - dt, 0.0, total)))
				sustain = int(round(clampf(float(s.sustain) + dl * 256.0, 0.0, 256.0)))
		changed.emit()
		accept_event()
		queue_redraw()
