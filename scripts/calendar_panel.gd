extends Window
## 日历（0.0.1 公历月视图 → 0.0.2 批B 双轨）：点日期跳转——保留当日的时刻，只换日期。
## 公历模式 = 月视图网格（Sakamoto 周头）；历法模式 = 世界 base_dates[].rules 的排布，
## 按有效条目（含插入月/闰日）逐格翻页，星期从锚日公历星期顺推。
## 嵌在主窗口内的子窗口（随主程序关闭）。跳转由主界面执行（本窗口只发信号）；
## “回到现在”同主菜单的「恢复现在」。

signal date_picked(year: int, month: int, day: int, entry_id: String)
signal now_requested

var ui_lang := "zh"    # 月份名（Localization months.<id>）跟随界面语言，主界面打开前塞进来
var mark_provider: Callable = Callable()  # (year, entry_id) -> {日: 节日名}；主界面绑定历法轨道
var _rules := {}       # 归一化历法规则；空 = 公历模式
var _year := 2026
var _month := 1
var _entries: Array = []   # 历法模式：当年的有效条目（days>0）
var _idx := 0              # 当前条目下标
var _current := {"year": 0, "month": 0, "day": 0}   # 主界面正在显示的那天（高亮用）

@onready var prev_btn: Button = $Panel/Column/Header/PrevBtn
@onready var next_btn: Button = $Panel/Column/Header/NextBtn
@onready var month_label: Label = $Panel/Column/Header/MonthLabel
@onready var day_grid: GridContainer = $Panel/Column/DayGrid
@onready var now_btn: Button = $Panel/Column/Footer/NowBtn
@onready var close_btn: Button = $Panel/Column/Footer/CloseBtn


func _ready() -> void:
	close_btn.pressed.connect(hide)
	now_btn.pressed.connect(_on_now)
	prev_btn.pressed.connect(_go_month.bind(-1))
	next_btn.pressed.connect(_go_month.bind(1))


func _unhandled_key_input(event: InputEvent) -> void:
	if visible and event.is_action_pressed("ui_cancel"):
		hide()


## 打开（公历模式）：current = 主界面正在显示的 {year, month, day}（高亮）。
func open(current: Dictionary) -> void:
	_rules = {}
	_current = current.duplicate()
	_year = int(current.get("year", 2026))
	_month = int(current.get("month", 1))
	_rebuild()
	if visible:
		grab_focus()
	else:
		popup_centered()


## 打开（历法模式，批B）：current = 主界面正在显示的 {year, mi, d, id, insert}。
func open_rules(rules: Dictionary, current: Dictionary) -> void:
	_rules = rules
	_year = int(current.get("year", 0))
	_entries = CalendarRules.active_months(rules, _year)
	var want := str(current.get("id", ""))
	_idx = 0
	for k in _entries.size():
		if str(_entries[k].id) == want:
			_idx = k
			break
	_current = {
		"year": _year, "month": int(current.get("mi", 0)),
		"day": int(current.get("d", 0)), "id": want,
	}
	_rebuild()
	if visible:
		grab_focus()
	else:
		popup_centered()


func _go_month(delta: int) -> void:
	if _cal_mode():
		# 步进式跨年回卷：下一条 = 本年下一条目或次年第一条；prev 同理。守卫防全零年历。
		var guard := 0
		while guard < 400 and delta != 0:
			guard += 1
			if _entries.is_empty():
				_entries = CalendarRules.active_months(_rules, _year)
			if _entries.is_empty():
				_idx = 0
				break
			if delta > 0:
				if _idx < _entries.size() - 1:
					_idx += 1
					delta = 0
				else:
					_year += 1
					_entries = CalendarRules.active_months(_rules, _year)
					if _entries.is_empty():
						_idx = 0
						delta = 0
					else:
						_idx = 0
						delta -= 1
			else:
				if _idx > 0:
					_idx -= 1
					delta = 0
				else:
					_year -= 1
					_entries = CalendarRules.active_months(_rules, _year)
					if _entries.is_empty():
						_idx = 0
						delta = 0
					else:
						_idx = _entries.size() - 1
						delta += 1
		_rebuild()
		return
	_month += delta
	if _month < 1:
		_month = 12
		_year -= 1
	elif _month > 12:
		_month = 1
		_year += 1
	_rebuild()


func _on_now() -> void:
	now_requested.emit()
	hide()


func _cal_mode() -> bool:
	return not _rules.is_empty()


## 条目标题：Localization months.<id>（沿同类回退链）→ 基准月 “N 月” → 插入月用 id。
func _entry_name(entry: Dictionary) -> String:
	var id := str(entry.id)
	var v := SettingsStore.loc_text("months", id, ui_lang)
	if not v.is_empty():
		return v
	if bool(entry.get("insert", false)):
		return id
	return UiText.f("%d月", [int(entry.mi)])


func _rebuild() -> void:
	for c in day_grid.get_children():
		day_grid.remove_child(c)
		c.queue_free()
	if _cal_mode():
		_rebuild_rules()
		return
	month_label.text = UiText.f("%d 年 %d 月", [_year, _month])
	var main := get_parent()  # 主界面控制器：借用它的星期算法（0=周日）
	var lead := 0
	if main != null and main.get("_weekday") != null:
		lead = main._weekday(_year, _month, 1)
	for i in lead:
		var pad := Control.new()
		pad.custom_minimum_size = Vector2(44, 30)
		day_grid.add_child(pad)
	var days: int = WeatherEngine._days_in_month(_year, _month)
	var marks := _day_marks(str(_month))
	for d in range(1, days + 1):
		var btn := _day_button(d,
				int(_current.get("year", 0)) == _year and int(_current.get("month", 0)) == _month
				and int(_current.get("day", 0)) == d,
				str(marks.get(d, "")))
		var day := d
		btn.pressed.connect(func() -> void:
			date_picked.emit(_year, _month, day, "")
			_current = {"year": _year, "month": _month, "day": day, "id": str(_month)}
			_rebuild()
			hide())
		day_grid.add_child(btn)


func _rebuild_rules() -> void:
	if _entries.is_empty():
		_entries = CalendarRules.active_months(_rules, _year)
	if _entries.is_empty():
		month_label.text = UiText.f("%d 年", [_year])
		return
	var entry: Dictionary = _entries[_idx]
	month_label.text = UiText.f("%d 年 %s", [_year, _entry_name(entry)])
	# 该条目首日的星期：锚日公历星期 + 天数顺推
	var dn := CalendarRules.date_to_day_id(_rules, _year, str(entry.id), 1)
	var lead := CalendarRules.weekday_of(_rules, dn) if dn >= 0 else 0
	for i in lead:
		var pad := Control.new()
		pad.custom_minimum_size = Vector2(44, 30)
		day_grid.add_child(pad)
	var days: int = int(entry.days)
	var cur_id := str(_current.get("id", ""))
	var marks := _day_marks(cur_id if not cur_id.is_empty() else str(entry.id))
	for d in range(1, days + 1):
		var btn := _day_button(d,
				int(_current.get("year", 0)) == _year and cur_id == str(entry.id)
				and int(_current.get("day", 0)) == d,
				str(marks.get(d, "")))
		var day := d
		var eid := str(entry.id)
		var mi := int(entry.mi)
		var yy := _year
		btn.pressed.connect(func() -> void:
			date_picked.emit(yy, mi, day, eid)
			_current = {"year": yy, "month": mi, "day": day, "id": eid}
			_rebuild()
			hide())
		day_grid.add_child(btn)


func _day_button(d: int, is_current: bool, fest_mark := "") -> Button:
	var btn := Button.new()
	btn.text = str(d) if fest_mark.is_empty() else "%d
%s" % [d, fest_mark]
	btn.custom_minimum_size = Vector2(44, 46 if not fest_mark.is_empty() else 30)
	if is_current:
		btn.add_theme_color_override("font_color", Color(1.0, 0.72, 0.3))
	elif not fest_mark.is_empty():
		btn.add_theme_color_override("font_color", Color(0.55, 0.85, 0.95))
	return btn


## 当月节日下标：mark_provider(year, entry_id) 由主界面绑定（按历法轨道过滤，批复：翻月即推算）。
func _day_marks(entry_id: String) -> Dictionary:
	if not mark_provider.is_valid():
		return {}
	var v: Variant = mark_provider.call(_year, entry_id)
	return v if typeof(v) == TYPE_DICTIONARY else {}
