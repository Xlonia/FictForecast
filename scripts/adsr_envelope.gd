extends Control
## ADSR 包络可视化组件（批Q 批复）：**命中城市后**对该城施加的气候变化强度包络。
## A/D/R = 整数小时；S = 0..256 整数（S÷256 = 延音强度倍乘）；**Sustain 不放不结束**——
## 命中后 A/D 相位，然后无限延音，R 从「覆盖终止」（现象离开该城）起算。
## 组件里 life_hours = 演示视界（假设的覆盖时长，虚线=离开点），释放画在其后。
## 命中相位纯函数委托 WeatherEngine.adsr_hold；数值真值在现象 life 字段。

signal changed

var life_hours := 96
var attack := 12   # 整数小时：命中 → 最大力度
var decay := 12    # 整数小时：最大 → 延音电平
var sustain := 154 # 0..256 整数：延音强度倍乘（S/256）
var release := 24  # 整数小时：延音电平 → 0（自 life−R 起）
var can_edit := true

const HANDLE_R := 7.0
const DEMO_SUSTAIN := 168.0  # 固定示意延音窗（小时）：S 无时间概念，真实时长由覆盖终止决定
var _drag := -1  # 0=A末 1=D末 2=R末（可拖）；「离」=只读标记
var _drag_start_mouse := Vector2.ZERO
var _drag_start_vals := {}
var _drag_span := 1.0  # 按下时冻结的横轴跨度——拖动期间位移换算恒定，杜绝反馈失控


## 包络纯函数（演示视界版）：t < life_h = 命中相位（A/D/无限延音）；
## t ≥ life_h = 离开后的释放尾（延音电平 × (1 − 释放小时/R)）。
static func value_at(t_h: float, life_h: float, a_h: float, d_h: float,
		s_lvl: float, r_h: float) -> float:
	if t_h <= 0.0:
		return 0.0
	if t_h < life_h:
		return WeatherEngine.adsr_hold(t_h, a_h, d_h, s_lvl)
	var tr := t_h - life_h
	return s_lvl * clampf(1.0 - tr / maxf(0.01, r_h), 0.0, 1.0)


## 横轴跨度 = A + D + 固定示意延音窗 + R（与「离」演示位无关——时间概念撤出 S）。
func _total() -> float:
	return float(attack) + float(decay) + DEMO_SUSTAIN


func _span() -> float:
	return maxf(1.0, _total() + maxf(0.0, float(release)))


func _fx(x: float) -> float:
	return x / _span() * maxf(10.0, size.x - 12.0) + 6.0


func _xf(px: float) -> float:
	return (px - 6.0) / maxf(10.0, size.x - 12.0) * _span()


## 拖拽中位移换算：用按下时冻结的跨度（_span 会随被拖值变化，直接用会反馈失控）。
func _xf_frozen(px: float) -> float:
	return (px - 6.0) / maxf(10.0, size.x - 12.0) * _drag_span


func _fy(level: float) -> float:
	return size.y - 8.0 - level * (size.y - 20.0)


func _yf(py: float) -> float:
	return clampf((size.y - 8.0 - py) / maxf(1.0, size.y - 20.0), 0.0, 1.0)


func _handles() -> Array:
	var a := float(attack)
	var de := a + float(decay)
	return [
		{"x": a, "y": 1.0},
		{"x": de, "y": float(sustain) / 256.0},
		{"x": _total(), "y": float(sustain) / 256.0},  # 离开标记：只读示意（真实=覆盖终止）
		{"x": _total() + float(release), "y": 0.0},     # 释放尾终点（可拖=R）
	]


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.08, 0.1, 0.14, 0.9), false, 1.0)
	var pts := PackedVector2Array()
	var steps := 64
	for k in steps + 1:
		var t_h := _span() * k / steps
		var v := 0.0
		if t_h < _total():
			v = value_at(t_h, _total(), float(attack), float(decay),
					float(sustain) / 256.0, float(release))
		else:
			var tr := t_h - _total()
			v = float(sustain) / 256.0 * clampf(1.0 - tr / maxf(0.01, float(release)), 0.0, 1.0)
		pts.append(Vector2(_fx(t_h), _fy(v)))
	draw_polyline(pts, Color(0.55, 0.85, 0.95), 2.0)
	draw_line(Vector2(_fx(0), _fy(0)), Vector2(_fx(_span()), _fy(0)), Color(0.3, 0.36, 0.45), 1.0)
	# 离开点（覆盖终止演示位）虚线：其后为释放尾
	var nof := _fx(_total())
	for k in 6:
		var y0 := 8.0 + float(k) * (size.y - 18.0) / 6.0
		draw_line(Vector2(nof, y0), Vector2(nof, y0 + (size.y - 18.0) / 12.0), Color(0.45, 0.52, 0.62), 1.0)
	for k in _handles().size():
		var h: Dictionary = _handles()[k]
		var pos := Vector2(_fx(h.x), _fy(h.y))
		var col := Color(0.6, 0.66, 0.76) if k == 3 else (Color(1.0, 0.72, 0.3) if _drag == k else Color(0.95, 0.97, 1.0))
		draw_circle(pos, HANDLE_R, col)
		draw_arc(pos, HANDLE_R, 0.0, TAU, 24, Color(0.2, 0.24, 0.3), 1.5)
	var tags := ["A", "D", "离(只读)", "R"]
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
			for k in [0, 1, 3]:  # 离开标记只读（S 的时长由覆盖终止决定，不在包络里配）
				var h: Dictionary = _handles()[k]
				var dist: float = Vector2(event.position - Vector2(_fx(h.x), _fy(h.y))).length()
				if dist < best_d:
					best_d = dist
					best = k
			_drag = best
			_drag_span = _span()  # 冻结跨度：拖动期间位移换算恒定（杜绝反馈失控）
			if best >= 0:
				_drag_start_mouse = event.position
				_drag_start_vals = {"attack": float(attack), "decay": float(decay),
						"sustain": float(sustain), "release": float(release),
						"life_hours": float(life_hours)}
		else:
			_drag = -1
		accept_event()
		queue_redraw()
	elif event is InputEventMouseMotion and _drag >= 0:
		var dt := _xf_frozen(event.position.x) - _xf_frozen(_drag_start_mouse.x)
		var dl := _yf(event.position.y) - _yf(_drag_start_mouse.y)
		var s: Dictionary = _drag_start_vals
		match _drag:
			0:
				attack = int(round(maxf(0.0, float(s.attack) + dt)))
			1:
				decay = int(round(maxf(0.1, float(s.decay) + dt)))
				sustain = int(round(clampf(float(s.sustain) + dl * 256.0, 0.0, 256.0)))
			3:
				release = int(round(clampf(float(s.release) + dt, 0.0, 1000000.0)))
		changed.emit()
		accept_event()
		queue_redraw()
