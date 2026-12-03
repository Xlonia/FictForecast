extends Window
## 日历（0.0.1 公历月视图 → 0.0.2 批B 双轨 → 批K 双历同屏）：
## · 显示轨道可切换：「主⇄副」按钮互换主/副历法视图，正在看的日期跨历法换算后保持
##   （换算由主界面提供的 date_convert 完成——锚历帧细节不进本窗口）。
## · 副历法下标：每天下方标注**另一历法**的日期（批K 批复 1b，如现实中国日历的农历小字），
##   格式随城市 alt_sub：汉字数字 / 罗马数字 / 阿拉伯数字；**月首日显示月份名**
##   （months.<id> 本地化名，回退「N 月」——如中国阴历的「正月」）。
## · 节日下标跨历法合并（批K 批复 1a）：城市主/副历法的节日都在格内标出——
##   桂正两历并用，副历法节日同样显示（如现实中国的春节与元旦同日同屏）。
## 跳转由主界面执行（本窗口只发信号）；「回到现在」同主菜单的「恢复现在」。

signal date_picked(year: int, month: int, day: int, entry_id: String)
signal now_requested
signal swap_requested(view: Dictionary)   # {year, mi, day, id, track}——主界面换算后重开
signal ann_changed(enabled: bool)         # 副历法下标开关（主界面持久化到偏好）

var ui_lang := "zh"
var mark_provider: Callable = Callable()  # (year, entry_id, mi, days, track) -> {日: 节日名}
var date_convert: Callable = Callable()   # (year, mi, day, from_track, to_track) -> {y, mi, d, id}
var _rules := {}       # 正在显示的历法规则；空 = 公历模式
var _other_rules := {}  # 另一轨道的规则（下标/切换用）
var _track := 0        # 正在显示的轨道（0=主历 1=副历）
var _year := 2026
var _month := 1
var _entries: Array = []   # 历法模式：当年的有效条目（days>0）
var _idx := 0              # 当前条目下标
var _current := {"year": 0, "month": 0, "day": 0}   # 正在显示的那天（高亮用）
var sub_format := "hanzi"  # 城市副历法下标格式：""=无 / hanzi / roman / arabic
var ann_enabled := true    # 副历法下标开关（面板级，偏好持久化）

@onready var prev_btn: Button = $Panel/Column/Header/PrevBtn
@onready var next_btn: Button = $Panel/Column/Header/NextBtn
@onready var swap_btn: Button = $Panel/Column/Header/SwapBtn
@onready var ann_check: CheckBox = $Panel/Column/Header/AnnCheck
@onready var month_label: Label = $Panel/Column/Header/MonthLabel
@onready var day_grid: GridContainer = $Panel/Column/DayGrid
@onready var now_btn: Button = $Panel/Column/Footer/NowBtn
@onready var close_btn: Button = $Panel/Column/Footer/CloseBtn


func _ready() -> void:
	close_btn.pressed.connect(hide)
	close_requested.connect(hide)  # 右上角叉：内嵌 Window 只发信号不自动关（批Q 修复）
	now_btn.pressed.connect(_on_now)
	prev_btn.pressed.connect(_go_month.bind(-1))
	next_btn.pressed.connect(_go_month.bind(1))
	swap_btn.pressed.connect(_on_swap)
	ann_check.toggled.connect(func(pressed: bool) -> void:
		ann_enabled = pressed
		ann_changed.emit(pressed)
		_rebuild())


func _unhandled_key_input(event: InputEvent) -> void:
	if visible and event.is_action_pressed("ui_cancel"):
		hide()


## 打开（公历模式，track 0）：current = 主界面正在显示的 {year, month, day}（高亮）。
func open(current: Dictionary, other_rules: Dictionary, sub_fmt: String, ann: bool) -> void:
	_rules = {}
	_other_rules = other_rules
	_track = 0
	sub_format = sub_fmt
	ann_enabled = ann
	ann_check.set_pressed_no_signal(ann)
	_current = current.duplicate()
	_year = int(current.get("year", 2026))
	_month = int(current.get("month", 1))
	_rebuild()
	_popup()


## 打开（历法模式，批B/批K）：current = 主界面正在显示的 {year, mi, d, id, insert}。
func open_rules(rules: Dictionary, current: Dictionary, other_rules: Dictionary,
		track: int, sub_fmt: String, ann: bool) -> void:
	_rules = rules
	_other_rules = other_rules
	_track = track
	sub_format = sub_fmt
	ann_enabled = ann
	ann_check.set_pressed_no_signal(ann)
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
	_popup()


func _popup() -> void:
	if visible:
		grab_focus()
	else:
		popup_centered()


## 主⇄副切换（批K 批复 1b 模式一）：把正在看的日期交给主界面跨历法换算后重开本窗口。
func _on_swap() -> void:
	swap_requested.emit({
		"year": _year,
		"mi": int(_current.get("month", _month)),
		"day": int(_current.get("day", 1)),
		"id": str(_current.get("id", "")),
		"track": _track,
	})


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
	var marks := _day_marks(str(_month), _month, days)
	for d in range(1, days + 1):
		var btn := _day_button(d,
				int(_current.get("year", 0)) == _year and int(_current.get("month", 0)) == _month
				and int(_current.get("day", 0)) == d,
				str(marks.get(d, "")), _sub_text(_month, d))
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
	var marks := _day_marks(str(entry.id), int(entry.mi), days)  # 批H：按显示条目取标记
	for d in range(1, days + 1):
		var btn := _day_button(d,
				int(_current.get("year", 0)) == _year and cur_id == str(entry.id)
				and int(_current.get("day", 0)) == d,
				str(marks.get(d, "")), _sub_text(int(entry.mi), d))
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


## 副历法下标（批K 批复 1b）：另一历法在这一天的日期表达——
## 月首日显示该月月份名（months.<id> 本地化，回退「N 月」），其余日按城市格式换数字。
func _sub_text(mi: int, d: int) -> String:
	if not ann_enabled or sub_format.is_empty() or _other_rules.is_empty():
		return ""
	if not date_convert.is_valid():
		return ""
	var od: Dictionary = date_convert.call(_year, mi, d, _track, 1 - _track)
	if od.is_empty():
		return ""
	if int(od.d) == 1:
		var name := SettingsStore.loc_text("months", str(od.id), ui_lang)
		if not name.is_empty():
			return name
		return UiText.f("%d月", [int(od.mi)])
	match sub_format:
		"hanzi":
			return AbsoluteCycles.hanzi_numeral(int(od.d))
		"roman":
			return AbsoluteCycles.roman_numeral(int(od.d))
		_:
			return str(int(od.d))


func _day_button(d: int, is_current: bool, fest_mark := "", sub_text := "") -> Button:
	var btn := Button.new()
	var lines := PackedStringArray([str(d)])
	if not sub_text.is_empty():
		lines.append(sub_text)
	if not fest_mark.is_empty():
		lines.append(fest_mark)
	btn.text = "\n".join(lines)
	btn.custom_minimum_size = Vector2(44, 30 + 16 * (lines.size() - 1))
	if is_current:
		btn.add_theme_color_override("font_color", Color(1.0, 0.72, 0.3))
	elif not fest_mark.is_empty():
		btn.add_theme_color_override("font_color", Color(0.55, 0.85, 0.95))
	return btn


## 当月节日下标（批K 扩展）：主界面合并**两条历法轨道**的节日（副历法节日同屏，
## 批复 1a「春节与元旦同日同屏」）——按正在显示的轨道取本轨道节日，其余日跨历法换算取另一轨道。
func _day_marks(entry_id: String, mi: int, days: int) -> Dictionary:
	if not mark_provider.is_valid():
		return {}
	var v: Variant = mark_provider.call(_year, entry_id, mi, days, _track)
	return v if typeof(v) == TYPE_DICTIONARY else {}
