class_name SettingsStore
extends RefCounted
## 城市与世界的配置存取（JSON）+ 本地化（MiniYaml）+ 软件偏好。
##
## 目录约定（随工程走；导出后迁移到用户目录是后续工作）：
##   res://Worlds/<世界ID>.json   世界设置：seed / base_times / calendars / map（参考图与投影）
##   res://Cities/<城市ID>.json   城市设置：long/lati/alti/anchor/map_x/map_y/times/timez/calendar/wallpaper/effects
##                                （城市ID = Climate/<城市ID>.csv 的文件名；name 走本地化 YAML）
##   res://Localization/<语言>.yaml  本地化：一语言一文件；组 cities / worlds / phenomena 下的 键 → 显示名，
##                                组 ui 下的 中文原文 → 界面译文（见 UiText）
##   res://Localization/<语言>.json  语言定义：name（语言自己的名字）/ font（该语言用的字体，留空不覆盖）
##   user://preferences.json      软件偏好（凌驾于世界/城市设置之上；每台机器每个用户一份）
##
## 字段骨架严格对应《幻想气象局.md》的「城市设置」「世界设置」两节。
## 默认值策略（文档口径）：times/calendar 非法或留空 → UTC / 公历；
## world 字段为本次新增的骨架决定（城市归属哪个世界，文档未明列但结构上必需）。
## zh 是显示名的基准语言：其它语言缺条目时回退到 zh（编辑器里录入的名字）。

const DEFAULT_LANG := "zh"
const THEME_PATH := "res://theme/main_theme.tres"

# ———————— 数据根（m3.11 批复：导出版数据外置）——————
## 运行期解析的数据根目录（Climate/Worlds/Cities/Localization/Maps 都挂在它下面）：
##   1. 命令行 --data-dir=<路径>（最高优先，打包/多存档场景）
##   2. 环境变量 FF_DATA_DIR（开发/测试钩子）
##   3. 开发环境（工程内跑，OS.has_feature("editor")）→ res://，行为与 0.0.1 完全一致
##   4. 导出版 → exe 同级的 data/（package_export.py 把数据复制到那里；pck 里不带数据）
## 注意：代码/场景/主题仍在 pck 里（导出后只读）——可改的只有 data/ 下的数据。
static var _data_root := ""  # 计算缓存（默认根只算一次；env/参数每次都查，方便测试覆盖）


static func data_root() -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--data-dir="):
			return arg.substr("--data-dir=".length())
	var env := OS.get_environment("FF_DATA_DIR")
	if not env.is_empty():
		return env
	if _data_root.is_empty():
		_data_root = "res://" if OS.has_feature("editor") or OS.has_feature("web") \
				else OS.get_executable_path().get_base_dir().path_join("data")
	return _data_root


static func worlds_dir() -> String:
	return data_root().path_join("Worlds")


static func cities_dir() -> String:
	return data_root().path_join("Cities")


static func climate_dir() -> String:
	return data_root().path_join("Climate")


static func maps_dir() -> String:
	return data_root().path_join("Maps")


static func loc_dir() -> String:
	return data_root().path_join("Localization")


static func loc_file() -> String:
	return loc_dir().path_join("zh.yaml")


## res:// 开头的数据路径 → 数据根下的真实文件（导出版数据外置后，老配置里的
## "res://Maps/..." 依然指向 data/Maps/...）；其余原样返回。
static func resolve_media_path(path: String) -> String:
	return data_root().path_join(path.substr("res://".length())) if path.begins_with("res://") else path


## 转成操作系统绝对路径（FileAccess/DirAccess/copy 等需要真路径的场景；
## res:// 与 user:// 走引擎翻译，其余原样）。
static func os_path(path: String) -> String:
	return ProjectSettings.globalize_path(path) if path.begins_with("res://") or path.begins_with("user://") else path


## 数据目录可写性（m3.12 批复）：写删一个探针文件实测。不缓存结果——
## 状态栏每次刷新都重测（代价是一次小文件读写，只在低频路径调用）。
static func data_writable() -> bool:
	var probe := data_root().path_join(".write_probe")
	var f := FileAccess.open(probe, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string("ok")
	f.close()
	DirAccess.remove_absolute(probe)
	return true

const WORLD_DEFAULTS := {
	"seed": "",
	"base_times": [],  # [{ "id": String, "offset_minutes": int }] 基准时间（时区偏差分钟，投射到 0° 经线）
	"calendars": [],   # [{ "id", "offset_days"?, "rules"?, "anchor": bool, "core": bool }]
	# 世界历法（批J 批复：伪公历职责拆分）——anchor=锚定历（绝对公历锚定+公转校准），
	# core=气候中核历（气候月份划分+种子日期；无闰月、月长方差受限、月份数互异）
	# —— 波动与日照参数（m2 批复：参数摆位，数值先给默认，具体定值后续再调）——
	"axial_tilt_deg": 23.44,     # 地轴倾斜角：日照随纬度/季节分布的基础
	"day_hours": 24.0,           # 一日小时数（自定义世界昼夜基准）
	"month_temp_sigma": 2.2,     # 月内每日温度波动幅度 σ（℃）——“这个月每天正负多少度”
	"month_smoothing": 0.5,      # 月内噪音平滑度 0..1——“让它稳定或者平滑一些”
	"monthly_total_strength": 0.0,   # 月总量对账强度 0..1——“凑齐降水和月积温”
	"phenomena_spread_days": 7.0,    # 现象出现日期离散（正态 σ·天）——“分布系数由用户来调整”
	"month_blend": 1.0,          # 月平滑强度（气候现象实现案 T2）：1=彻底平滑（月中1→月界0.5 余弦权，
	                             #  全年无任何一天的阶跃），0=旧锐切（仅兼容逃生）
	"orbital_days": 365.2422,    # 公转周期（地球日；回归年口径，岁差=0.0.3 待办）
	"rotation_days": 0.99727,    # 自转周期（地球日，恒星日口径；逆行取负，如金星 -243.025）
	"anchor_calendar": "",   # 世界锚定历 = calendars 里 anchor 标记的条目 id；空 = 裁剪公历默认（批J）
	"world_core": "",        # 世界气候中核历 = calendars 里 core 标记的条目 id；空 = 12 月均分默认（批J）
	"annual_compensation": 0.0,      # 年度补偿强度 0..1——异常雨热三步中和的 AB/B 步骤（引擎未实装，先摆位）
	"map": {},  # 世界参考图与投影 { image, projection, lon_span, lat_top, lat_bottom, center_long }——骨架见 MapProjection.DEFAULTS
}

## 软件偏好（《幻想气象局.md》「软件系统设置」）。文件：user://preferences.json。
## 日期格式模板（批复：偏好设置可改）默认值；占位符见 AbsoluteCycles.format_date。
const DEFAULT_DATE_FORMAT := "{y}年{name}{d}日 {wd}"

## 时间格式模板（批T 批复「日期/时间格式」：与日期模板同级的全局偏好，本地化页可改）；
## 占位符见 AbsoluteCycles.format_time——**一律带花括号**（不带花括号的文字按原样显示）。
## 默认保持原时钟观感。
const DEFAULT_TIME_FORMAT := "{HH}:{mm}:{ss}"

const PREFS_DEFAULTS := {
	"default_city": "",       # 偏好城市：启动时默认展示的城市 ID；留空 = 上次展示的城市
	"last_city": "",          # 上次展示的城市 ID（程序自动记录，启动时用它回填）
	"ui_lang": "zh",          # 界面语言：读 Localization/<语言>.yaml 的 ui 组，缺译文回退中文原文
	"city_name_lang": "zh",   # 城市名称语言：读 Localization/<语言>.yaml 的 cities 组，缺条目回退 zh
	"city_sub_lang": "en",    # 城市副标题语言：主名旁边的小字；留空 = 不显示（0.0.1 收官批复：默认英语）
	"map_import_copy": true,  # 导入参考图时复制到工程 Maps/<世界>/（世界文件夹整体拷走即可分享）
	"panel_opacity": 0.9,     # 界面背景不透明度 0..1（1 = 完全不透明）
	"date_format": DEFAULT_DATE_FORMAT,  # 日期格式模板（批C 前置批复：偏好设置可改）
	"time_format": DEFAULT_TIME_FORMAT,  # 时间格式模板（批T 批复：本地化页可改）
	"festival_in_clock": true,  # 节日标注在日期后（批D 批复：由用户决定）
	"cal_panel_ann": true,  # 日历面板副历法下标开关（批K 批复 1b：面板级，持久化）
}

const ANCHOR_LATLONG := "latlong"  # 经纬度为准：图上位置随地图配置移动
const ANCHOR_MAP := "map"          # 图上位置为准：经纬度由地图配置换算（新城市默认）

const CITY_DEFAULTS := {
	"world": "",
	"long": 0.0,
	"lati": 0.0,
	"alti": 0.0,
	"times": "",     # 引用世界 base_times 的 id；非法/空 → UTC
	"timez": 0,      # 时区偏差（分钟）
	"calendar": "",  # 引用世界历法（calendars）的 id；非法/空 → 公历
	"calendar_alt": "",  # 副历法（批B，可空）：引用另一条历法的 id，仅作显示（DeepSeek 双历方案）
	"alt_sub": "hanzi",  # 副历法下标格式（批K 批复 1b）：""=无 / hanzi=汉字数字 / roman=罗马数字 / arabic=阿拉伯数字
	                     # 日历面板每天下方标注另一历法的日期；月首日显示月份名（如中国阴历的「正月」）
	"climate_stability": 1.0,  # 气候稳定度（气候现象实现案 T1，批复 §五-3）：年平面噪声乘数 0.2~2.0
	"phen_smoothing": 0.0,     # 现象包络平滑（实现案 §五-1 批复：高斯模糊 σ·天，削包络最尖锐处；0=关）
	"festivals": [], # 节日列表 id 数组（批C：多选分配，地方/通用列表并存——香港双节日模式）
	"wallpaper": {}, # { 系列id: [路径, …] }
	"effects": {},   # { 系列id: [标识, …] }
	# 坐标锚定方式（m3.8 / 收官批复：新城市默认锚定图上位置——拖到哪就是哪）：
	#   latlong = 经纬度为准（输入框锁定）——在图上的位置随世界地图配置移动
	#   map     = 参考图上的位置为准——调整 0° 经线 / 赤道 / 投影时城市不跑位，经纬度由地图配置换算
	"anchor": "map",
	"map_x": 0.0,    # anchor=map：城市在参考图上的归一化位置（0..1，左上为原点）
	"map_y": 0.0,
}

## 编辑器单实例锁（0.0.1 收官批复）：文件里记 PID；进程死了锁自动作废。
const EDITOR_LOCK_FILE := "user://editor.lock"

# ———————— 标准现实语言与同类文字回退链（m3.10 批复）——————
## 防止自设语言代码混乱、互相不能互通：主要现实语言的预设地名 yaml 随程序发布
## （Localization/<代码>.yaml + <代码>.json），新建城市/世界的地名键自动补进所有标准语言（留空）。
## 留空的键按**同类文字**回退链替补；虚构/自定义语言不在类里，只回退 zh。
const SCRIPT_CLASSES := {
	"hanzi": ["zh", "ja", "ko", "yue"],                     # 汉字类：留空互相替补，优先汉语
	"latin": ["de", "it", "es", "en", "fr", "pt", "nl",     # 拉丁文类（批复优先顺序）：
		"pl", "sv", "ro", "id", "vi", "tl", "tr"],
	"cyrillic": ["ru", "uk", "sr"],                         # 西里尔文类：优先俄语
}
# 注：印地语(hi)、乌尔都语(ur) 两种文字体系独立，批复未归类——不在类链里，只回退 zh。


## 查名顺序：语言自己 → 同类文字（按批复优先序）→ zh（显示名基准）→ 无（调用方回退 id）。
static func fallback_chain(lang: String) -> Array[String]:
	var out: Array[String] = [lang]
	for cls in SCRIPT_CLASSES:
		var arr: Array = SCRIPT_CLASSES[cls]
		if arr.has(lang):
			for code in arr:
				if code != lang and not out.has(code):
					out.append(code)
			break
	if not out.has(DEFAULT_LANG):
		out.append(DEFAULT_LANG)
	return out


## 地名查找（城市/世界显示名）：沿回退链找第一个非空的值；全空返回 ""（调用方自行回退 id）。
## 链上每级都读**生效**本地化（散文件 + 内容包键级合并）。
static func _loc_lookup(group: String, key: String, lang: String) -> String:
	for code in fallback_chain(lang):
		var entries: Dictionary = load_language_merged(code).get(group, {})
		var v := str(entries.get(key, ""))
		if not v.is_empty():
			return v
	return ""


## 新建城市/世界的地名键：补进所有标准现实语言的 yaml（留空 = 按回退链替补）。
## zh 不补（实名由调用方写进 zh 表）；幻想/自定义语言不补——不与虚构语言混写。
## 幂等：已有该键（含空值）的语言文件不动。
static func seed_standard_name(group: String, key: String) -> void:
	for cls in SCRIPT_CLASSES:
		for code in SCRIPT_CLASSES[cls]:
			if code == DEFAULT_LANG:
				continue
			var res := load_localization_file(loc_path(code))
			var entries: Dictionary = res.data.get(group, {})
			if entries.has(key):
				continue
			if typeof(res.data.get(group, null)) != TYPE_DICTIONARY:
				res.data[group] = {}
			(res.data[group] as Dictionary)[key] = ""
			save_localization_file(loc_path(code), res.data)

## 语言定义（《幻想气象局.md》「自定义语言」：“一个加载字体的 json”）。文件：Localization/<语言代码>.json。
const LANG_DEF_DEFAULTS := {
	"name": "",   # 语言自己的名字（下拉框显示用；留空显示语言代码）
	"font": "",   # 该语言的字体文件路径；留空 = 不覆盖字体。虚构语言 = Unicode 原文的字体映射
}

static var _loc_cache := {}  # 本地化文件路径 → 数据（编辑器保存时刷新）

static var _prefs_file := ""  # 偏好文件路径缓存；开发辅助 FF_PREFS_FILE 可重定向（测试不污染真实偏好）

static var _font_cache := {}  # 字体路径 → FontFile（加载失败为 null）

static var _base_font: Font   # 主题原本的默认字体（语言字体缺字时的回退）


## 偏好文件路径：默认 user://preferences.json。
static func prefs_path() -> String:
	if _prefs_file.is_empty():
		var env := OS.get_environment("FF_PREFS_FILE")
		_prefs_file = env if not env.is_empty() else "user://preferences.json"
	return _prefs_file


static func load_preferences() -> Dictionary:
	var out := _load_json(prefs_path(), PREFS_DEFAULTS)
	out["panel_opacity"] = clampf(float(out["panel_opacity"]), 0.0, 1.0)
	# 时间模板旧值防御（批T 探针实锤的坑）：占位符一律带花括号，无 "{" 的存量值
	# （旧默认或手误）按字面渲染成文字——回退到当前默认模板。
	var tf := str(out.get("time_format", DEFAULT_TIME_FORMAT))
	if not tf.contains("{"):
		out["time_format"] = DEFAULT_TIME_FORMAT
	return out


static func save_preferences(data: Dictionary) -> Error:
	return _save_json(prefs_path(), data)


## 创建目录与默认文件（已存在则不覆盖）。
static func ensure_defaults() -> void:
	DirAccess.make_dir_recursive_absolute(worlds_dir())
	DirAccess.make_dir_recursive_absolute(cities_dir())
	DirAccess.make_dir_recursive_absolute(loc_file().get_base_dir())
	if not FileAccess.file_exists(worlds_dir().path_join("default.json")):
		save_world("default", {
			"seed": "",
			"base_times": [{"id": "utc", "offset_minutes": 0}],
			"calendars": [{"id": "gregorian", "offset_days": 0}],
		})
	if not FileAccess.file_exists(loc_file()):
		var cities := {}
		for id in list_city_ids():
			cities[id] = id.capitalize()
		save_localization({"cities": cities, "worlds": {"default": "现实世界"}})


static func list_city_ids() -> Array[String]:
	var ids := _dir_csv_ids(climate_dir())
	for p in FfwPacks.pack_paths():
		for e in FfwPacks.entries(p):
			if e.begins_with("Climate/") and e.ends_with(".csv"):
				var id := e.get_file().get_basename()
				if not ids.has(id):
					ids.append(id)
	ids.sort()
	return ids


static func _dir_csv_ids(dir_path: String) -> Array[String]:
	var ids: Array[String] = []
	var dir := DirAccess.open(dir_path)
	if dir != null:
		for f in dir.get_files():
			if f.get_extension().to_lower() == "csv":
				ids.append(f.get_basename())
	return ids


static func list_world_ids() -> Array[String]:
	var ids: Array[String] = []
	var dir := DirAccess.open(worlds_dir())
	if dir != null:
		for f in dir.get_files():
			# 世界清单排除附属文件（现象/节日/势力模板，批C 起同样不算世界）
			if f.get_extension().to_lower() == "json" and not _is_world_sidecar(f):
				ids.append(f.get_basename())
	for p in FfwPacks.pack_paths():
		for e in FfwPacks.entries(p):
			if e.begins_with("Worlds/") and e.ends_with(".json") and not _is_world_sidecar(e):
				var id := e.get_file().get_basename()
				if not ids.has(id):
					ids.append(id)
	ids.sort()
	return ids


## Worlds/ 下的世界附属文件（不算是世界本身）。
static func _is_world_sidecar(name: String) -> bool:
	return name.ends_with(".phenomena.json") or name.ends_with(".festivals.json") \
			or name.ends_with(".factions.json")


## 读取某座城市的气候表：内容包优先（整文件覆盖），回落散文件；都没有返回 null。
## source_path 用于状态栏展示（包来源显示为 “ffw:<包名>!Climate/<id>.csv”）。
static func load_climate(id: String) -> ClimateData:
	var rel := "Climate/%s.csv" % id
	var pack := FfwPacks.winner_for(rel)
	if pack != "":
		return ClimateData.load_from_text(FfwPacks.read_text(pack, rel), id,
				"ffw:%s!%s" % [pack.get_file(), rel])
	var p := climate_dir().path_join(id + ".csv")
	if FileAccess.file_exists(p):
		return ClimateData.load_from_file(p)
	return null


static func load_world(id: String) -> Dictionary:
	var t := FfwPacks.read_data_text("Worlds/%s.json" % id)
	var path := worlds_dir().path_join(id + ".json")
	var parsed: Variant = null
	if t != "":
		parsed = JSON.parse_string(t)
	elif FileAccess.file_exists(path):
		var f := FileAccess.open(path, FileAccess.READ)
		if f != null:
			parsed = JSON.parse_string(f.get_as_text())
	if typeof(parsed) == TYPE_DICTIONARY:
		return _complete_json(_migrate_world(parsed), WORLD_DEFAULTS)
	return _load_json(path, WORLD_DEFAULTS)


## 批J 迁移（幂等）：base_dates → calendars（锚定历/气候中核历角色标记）。
## 锚定载体 = climate_base 指向的条目；为空时取「无 rules 且 offset_days≠0」的伪公历载体
## （诺维拉 Xnidnisie 3000277——批G 后工作区曾被手动清空 climate_base，按裁定恢复锚定口径）。
## 载体为纯公历+天数差时物化公历月表：anchor{Y0-01-01} ↔ g{2026-01-01}，Y0 = 2026-01-01 + offset
## （种子/划分逐位等价旧引擎：abs = days_greg(伪日期) = days_greg(显示日期)）。
static func _migrate_world(data: Dictionary) -> Dictionary:
	if not data.has("base_dates"):
		return data
	var arr: Array = data.get("base_dates", [])
	var carrier := str(data.get("climate_base", ""))
	if carrier.is_empty():
		for bd in arr:
			if not (bd is Dictionary) or (bd as Dictionary).has("rules"):
				continue
			if int((bd as Dictionary).get("offset_days", 0)) != 0:
				carrier = str((bd as Dictionary).get("id", ""))
				break
	var out: Array = []
	for bd in arr:
		if not (bd is Dictionary):
			continue
		var e: Dictionary = (bd as Dictionary).duplicate(true)
		var is_carrier := carrier != "" and str(e.get("id", "")) == carrier
		if is_carrier and not e.has("rules"):
			# 物化公历月表：锚年原点 = 伪年 Y0-01-01 ↔ 公历 g0（= Y0-01-01 的现实日期）
			# —— 锚年取整年首（非平移后的当日），保证种子键与旧引擎逐位一致：
			# abs(伪日期) = days_greg(伪日期) − offset = days_greg(对应现实日期)
			var off := int(e.get("offset_days", 0))
			var y0 := AbsoluteCycles.civil_from_days(AbsoluteCycles.days_from_civil(2026, 1, 1) + off)
			var g0 := AbsoluteCycles.civil_from_days(AbsoluteCycles.days_from_civil(int(y0.y), 1, 1) - off)
			e["rules"] = {
				"anchor": {"y": int(y0.y), "m": 1, "d": 1,
					"g": {"y": int(g0.y), "m": int(g0.m), "d": int(g0.d)}},
				"months": gregorian_month_spec(),
			}
			e.erase("offset_days")
		if is_carrier:
			e["anchor"] = true
			e["core"] = true
			data["anchor_calendar"] = carrier  # 世界锚定历/世界中核历 = 伪公历载体（批复：基准日期设定改为锚定历）
			data["world_core"] = carrier
		out.append(e)
	data.erase("base_dates")
	data["calendars"] = out
	data.erase("climate_base")
	return data


## 完整公历月表（2 月置闰表达式按显示年 y——伪公历框架即纯公历时间线，批F/批J）。
static func gregorian_month_spec() -> Array:
	return [
		{"id": "m1", "days": 31}, {"id": "m2", "days": {
			"expr": "28 + int((posmod(y, 4) == 0 and posmod(y, 100) != 0) or posmod(y, 400) == 0)"},
		}, {"id": "m3", "days": 31}, {"id": "m4", "days": 30},
		{"id": "m5", "days": 31}, {"id": "m6", "days": 30}, {"id": "m7", "days": 31},
		{"id": "m8", "days": 31}, {"id": "m9", "days": 30}, {"id": "m10", "days": 31},
		{"id": "m11", "days": 30}, {"id": "m12", "days": 31},
	]


static func save_world(id: String, data: Dictionary) -> Error:
	return _save_json(worlds_dir().path_join(id + ".json"), data)


static func load_city(id: String) -> Dictionary:
	var rel := "Cities/%s.json" % id
	var t := FfwPacks.read_data_text(rel)
	if t != "":
		var parsed = JSON.parse_string(t)
		if typeof(parsed) == TYPE_DICTIONARY:
			return _complete_json(parsed, CITY_DEFAULTS)  # 包来源视为新数据：走新默认（锚定图上位置）
	var path := cities_dir().path_join(id + ".json")
	var out := _load_json(path, CITY_DEFAULTS)
	# 迁移：m3.8 之前的城市文件没有 anchor 字段——**旧文件**按“经纬度为准”理解（用户当年填的
	# 经纬度就是数据本体）；只有**没有文件的新城市**才用新默认（锚定图上位置，收官批复）。
	if FileAccess.file_exists(path):
		var f := FileAccess.open(path, FileAccess.READ)
		var parsed = JSON.parse_string(f.get_as_text()) if f != null else null
		if typeof(parsed) == TYPE_DICTIONARY and not parsed.has("anchor"):
			out["anchor"] = ANCHOR_LATLONG
	return out


static func save_city(id: String, data: Dictionary) -> Error:
	return _save_json(cities_dir().path_join(id + ".json"), data)


# ———————— 编辑器单实例锁 ————————

## 还活着的编辑器实例 PID（没有 / 进程已死返回 0）。
static func editor_lock_pid() -> int:
	if not FileAccess.file_exists(EDITOR_LOCK_FILE):
		return 0
	var f := FileAccess.open(EDITOR_LOCK_FILE, FileAccess.READ)
	var pid := int(f.get_as_text().strip_edges().to_int()) if f != null else 0
	if pid <= 0 or not OS.is_process_running(pid):
		return 0  # 崩溃残留：锁自动作废
	return pid


## 抢锁；已被别的进程持有返回 false（同进程重复实例化——测试场景——放行）。
static func acquire_editor_lock() -> bool:
	var pid := editor_lock_pid()
	if pid == OS.get_process_id():
		return true
	if pid > 0:
		return false
	var f := FileAccess.open(EDITOR_LOCK_FILE, FileAccess.WRITE)
	if f == null:
		return true  # 锁写不了就别挡着人用编辑器
	f.store_string(str(OS.get_process_id()))
	return true


## 释放自己持有的锁（崩溃后残留的锁由下次启动的 editor_lock_pid 作废）。
static func release_editor_lock() -> void:
	if editor_lock_pid() == OS.get_process_id() and FileAccess.file_exists(EDITOR_LOCK_FILE):
		DirAccess.remove_absolute(EDITOR_LOCK_FILE)


## 气候现象模板（挂在世界上；城市只能被影响，不参与现象的种子——批复口径）。
## 文件：Worlds/<世界ID>.phenomena.json；结构见编辑器「现象」页与
## docs/项目路线图-2026-11-22.md 的草案。
const PHENOMENA_DEFAULTS := {"phenomena": []}


static func phenomena_path(world_id: String) -> String:
	return worlds_dir().path_join(world_id + ".phenomena.json")


static func load_phenomena(world_id: String) -> Dictionary:
	var t := FfwPacks.read_data_text("Worlds/%s.phenomena.json" % world_id)
	if t != "":
		var parsed = JSON.parse_string(t)
		if typeof(parsed) == TYPE_DICTIONARY:
			return _complete_json(parsed, PHENOMENA_DEFAULTS)
	return _load_json(phenomena_path(world_id), PHENOMENA_DEFAULTS)


## 地理因子文件（气候现象实现案 §二-3）：Worlds/<世界ID>.phenofactors.json。
const PHENOFACTORS_DEFAULTS := {"factors": []}


static func phenofactors_path(world_id: String) -> String:
	return worlds_dir().path_join(world_id + ".phenofactors.json")


static func load_phenofactors(world_id: String) -> Dictionary:
	var t := FfwPacks.read_data_text("Worlds/%s.phenofactors.json" % world_id)
	if t != "":
		var parsed = JSON.parse_string(t)
		if typeof(parsed) == TYPE_DICTIONARY:
			return _complete_json(parsed, PHENOFACTORS_DEFAULTS)
	return _load_json(phenofactors_path(world_id), PHENOFACTORS_DEFAULTS)


static func save_phenofactors(world_id: String, data: Dictionary) -> Error:
	if not data.has("factors") or typeof(data["factors"]) != TYPE_ARRAY:
		push_error("save_phenofactors 拒绝写入：数据缺少 factors 数组（%s）" % phenofactors_path(world_id))
		return ERR_INVALID_DATA
	return _save_json(phenofactors_path(world_id), data)


const SVG_ASSETS_DEFAULTS := {"assets": []}


static func svg_assets_path(world_id: String) -> String:
	return "Worlds/%s.svgassets.json" % world_id


static func load_svg_assets(world_id: String) -> Dictionary:
	var t := FfwPacks.read_data_text("Worlds/%s.svgassets.json" % world_id)
	if t != "":
		var parsed = JSON.parse_string(t)
		if typeof(parsed) == TYPE_DICTIONARY:
			return _complete_json(parsed, SVG_ASSETS_DEFAULTS)
	return _load_json(svg_assets_path(world_id), SVG_ASSETS_DEFAULTS)


static func save_svg_assets(world_id: String, data: Dictionary) -> Error:
	if not data.has("assets") or typeof(data["assets"]) != TYPE_ARRAY:
		push_error("save_svg_assets 拒绝写入：数据缺少 assets 数组（%s）" % svg_assets_path(world_id))
		return ERR_INVALID_DATA
	for e in data["assets"]:
		if typeof(e) != TYPE_DICTIONARY or str(e.get("id", "")).is_empty():
			push_error("save_svg_assets 拒绝写入：assets 存在缺 id 的条目")
			return ERR_INVALID_DATA
	return _save_json(svg_assets_path(world_id), data)


static func save_phenomena(world_id: String, data: Dictionary) -> Error:
	# 形状防御：现象文件必须含 phenomena 数组；世界骨架（base_times 等）误入时拒绝写盘
	# （m3 曾发生世界数据被写进现象文件的事故，此防御保证两类文件互不污染）
	if not data.has("phenomena") or typeof(data["phenomena"]) != TYPE_ARRAY:
		push_error("save_phenomena 拒绝写入：数据缺少 phenomena 数组（%s）" % phenomena_path(world_id))
		return ERR_INVALID_DATA
	return _save_json(phenomena_path(world_id), data)


# ———————— 节日系统（批C 批复：城市多选分配节日列表，地方/通用并存）———————
## 列表定义在 Worlds/<世界ID>.festivals.json（历法绑定按该世界的 base_dates id）：
##   {"lists": {"common": [{"id","cal","mid","d"}, …], "local_west": […]}}
## 城市城市字段 festivals: [列表id, …] 多选分配（香港中英双节日模式）；
## 节日名称走 Localization 的 festivals.<id>（同类回退链）。

const FESTIVALS_DEFAULTS := {"lists": {}}


static func festivals_path(world_id: String) -> String:
	return worlds_dir().path_join(world_id + ".festivals.json")


static func load_world_festivals(world_id: String) -> Dictionary:
	var t := FfwPacks.read_data_text("Worlds/%s.festivals.json" % world_id)
	if t != "":
		var parsed = JSON.parse_string(t)
		if typeof(parsed) == TYPE_DICTIONARY:
			return _complete_json(parsed, FESTIVALS_DEFAULTS)
	return _load_json(festivals_path(world_id), FESTIVALS_DEFAULTS)


static func save_world_festivals(world_id: String, data: Dictionary) -> Error:
	# 形状防御：lists 必须是字典（防世界骨架/现象数据误入，同 phenomena 事故防御）
	if not data.has("lists") or typeof(data["lists"]) != TYPE_DICTIONARY:
		push_error("save_world_festivals 拒绝写入：数据缺少 lists 字典（%s）" % festivals_path(world_id))
		return ERR_INVALID_DATA
	return _save_json(festivals_path(world_id), data)


## 城市的节日并集：按城市 festivals 列表顺序展开（重复节日 id 先到先得），
## 只收录城市实际挂有的历法（cal = calendar 或 calendar_alt）——
## 不挂该历法的城市不庆祝该节（伏日：南桂正挂阳历、西北桂正挂阴历）。
static func festivals_for_city(city: Dictionary) -> Array:
	var out: Array = []
	var seen := {}
	var cal_ids := {}
	for c in [str(city.get("calendar", "")), str(city.get("calendar_alt", ""))]:
		if not c.is_empty():
			cal_ids[c] = true
	var wid := str(city.get("world", ""))
	if wid.is_empty() or not list_world_ids().has(wid):
		return out
	var wf := load_world_festivals(wid)
	var lists: Dictionary = wf.get("lists", {})
	for list_id in city.get("festivals", []):
		var entries: Variant = lists.get(str(list_id), null)
		if typeof(entries) != TYPE_ARRAY:
			continue
		for e in entries:
			if typeof(e) != TYPE_DICTIONARY:
				continue
			var fid := str(e.get("id", ""))
			if fid.is_empty() or seen.has(fid):
				continue
			if not cal_ids.has(str(e.get("cal", ""))):
				continue
			seen[fid] = true
			out.append({"list": str(list_id), "id": fid, "cal": str(e.get("cal", "")),
					"mid": str(e.get("mid", "")), "d": int(e.get("d", 1))})
	return out


## 某一历法轨道上「今天」的节日名（主/副历各调一次；date = 该历法的 sim_date）。
static func festival_names_for_track(city: Dictionary, cal_id: String,
		date: Dictionary, lang: String) -> Array:
	var out: Array = []
	for e in festivals_for_city(city):
		if str(e["cal"]) != str(cal_id):
			continue
		if str(e["mid"]) != str(date.get("id", "")):
			continue
		if int(date.get("d", 0)) != int(e["d"]):
			continue
		var n := _loc_lookup("festivals", str(e["id"]), lang)
		out.append(n if not n.is_empty() else str(e["id"]))
	return out


# ———————— 势力/国家（批D 前置批复：世界持定义、势力持分配模板、城市持覆盖）———————
## Worlds/<世界ID>.factions.json：
##   {"factions": {势力id: {"cities": [城市id…], "calendar": "", "calendar_alt": "",
##                           "festivals": [列表id…]}}}
## 「应用到成员城市」把势力的分配写进成员城市文件（城市字段仍是权威覆盖项，可再手改）；
## 势力名称走 Localization 的 factions.<id>（同类回退链）。

const FACTIONS_DEFAULTS := {"factions": {}}


static func factions_path(world_id: String) -> String:
	return worlds_dir().path_join(world_id + ".factions.json")


static func load_world_factions(world_id: String) -> Dictionary:
	var t := FfwPacks.read_data_text("Worlds/%s.factions.json" % world_id)
	if t != "":
		var parsed = JSON.parse_string(t)
		if typeof(parsed) == TYPE_DICTIONARY:
			return _complete_json(parsed, FACTIONS_DEFAULTS)
	return _load_json(factions_path(world_id), FACTIONS_DEFAULTS)


static func save_world_factions(world_id: String, data: Dictionary) -> Error:
	# 形状防御：factions 必须是字典（防世界骨架/现象/节日数据误入，同 phenomena 事故防御）
	if not data.has("factions") or typeof(data["factions"]) != TYPE_DICTIONARY:
		push_error("save_world_factions 拒绝写入：数据缺少 factions 字典（%s）" % factions_path(world_id))
		return ERR_INVALID_DATA
	return _save_json(factions_path(world_id), data)


## 势力分配下发：把该势力的历法基准/副历法/节日列表写进每个成员城市（城市文件逐个落盘）。
## 返回成功应用的城市数；势力不存在返回 -1。
static func apply_faction(world_id: String, faction_id: String) -> int:
	var f: Dictionary = load_world_factions(world_id).get("factions", {}).get(faction_id, {})
	if f.is_empty():
		return -1
	var ok := 0
	for cid in f.get("cities", []):
		var city_id := str(cid)
		if not list_city_ids().has(city_id):
			continue
		var cd := load_city(city_id)
		if str(cd.get("world", "")) != world_id:
			continue  # 不属于这个世界的城市不套用
		cd["calendar"] = str(f.get("calendar", ""))
		cd["calendar_alt"] = str(f.get("calendar_alt", ""))
		var fest: Array = []
		for x in f.get("festivals", []):
			fest.append(str(x))
		cd["festivals"] = fest
		if save_city(city_id, cd) == OK:
			ok += 1
	return ok


static func load_localization() -> Dictionary:
	return load_localization_file(loc_file())


static func save_localization(data: Dictionary) -> Error:
	return save_localization_file(loc_file(), data)


## 多语言支持（m3 批复：本地化界面每语言一个子页签）——
## Localization/<语言代码>.yaml，一个文件一种语言。
## 有文本（.yaml）或有语言定义（.json）都算一种语言。
static func list_languages() -> Array[String]:
	var langs := _dir_lang_codes(loc_dir())
	for p in FfwPacks.pack_paths():
		for e in FfwPacks.entries(p):
			if e.begins_with("Localization/"):
				var ext := e.get_extension().to_lower()
				if ext == "yaml" or ext == "json":
					var code := e.get_file().get_basename()
					if not langs.has(code):
						langs.append(code)
	langs.sort()
	if langs.is_empty():
		langs.append("zh")
	return langs


static func _dir_lang_codes(dir_path: String) -> Array[String]:
	var langs: Array[String] = []
	var dir := DirAccess.open(dir_path)
	if dir != null:
		for f in dir.get_files():
			var ext := f.get_extension().to_lower()
			if ext == "yaml" or ext == "json":
				var code := f.get_basename()
				if not langs.has(code):
					langs.append(code)
	return langs


static func loc_path(lang: String) -> String:
	return loc_dir().path_join(lang + ".yaml")


static func load_localization_file(path: String) -> Dictionary:
	if _loc_cache.has(path):
		return {"data": _loc_cache[path], "errors": []}
	var text := ""
	if FileAccess.file_exists(path):
		var f := FileAccess.open(path, FileAccess.READ)
		if f != null:
			text = f.get_as_text()
	var res := MiniYaml.parse(text)
	_loc_cache[path] = res.data
	return res


static func save_localization_file(path: String, data: Dictionary) -> Error:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(MiniYaml.dumps(data))
	_loc_cache[path] = data.duplicate(true)
	return OK


static func invalidate_localization_cache() -> void:
	_loc_cache.clear()
	FfwPacks.invalidate()  # 内容包缓存一并失效（「重新加载」等场景）


static var _ffw_loc := {}  # lang -> [签名, 合并后的字典]（键级覆盖缓存）


## 界面语言缓存失效（由 FfwPacks.invalidate 调用）。
static func invalidate_ffw_loc() -> void:
	_ffw_loc.clear()


## 某语言的**生效**本地化：data/ 散文件为基线，逐包把 ffw 的同路径文件按“组→键”合并覆盖。
## 这是显示名与界面译文的唯一读取口径（内容包的“不同表达文本”补丁由此生效）。
static func load_language_merged(lang: String) -> Dictionary:
	var packs := FfwPacks.pack_paths()
	var hit := {}
	var sig := ""
	for p in packs:
		if FfwPacks.entries(p).has("Localization/%s.yaml" % lang):
			hit[p] = true
			sig += p + "@" + str(FfwPacks._mtime(p)) + ";"
	if _ffw_loc.has(lang) and _ffw_loc[lang][0] == sig:
		return _ffw_loc[lang][1]
	var merged: Dictionary = load_localization_file(loc_path(lang)).data
	for p in packs:
		if not hit.has(p):
			continue
		var over: Dictionary = MiniYaml.parse(FfwPacks.read_text(p, "Localization/%s.yaml" % lang)).data
		for group in over:
			if not merged.has(group) or typeof(merged[group]) != TYPE_DICTIONARY:
				merged[group] = {}
			for key in over[group]:
				merged[group][key] = over[group][key]
	_ffw_loc[lang] = [sig, merged]
	return merged


# ———————— 语言定义（Localization/<语言代码>.json：名字 + 字体）———————

static func language_def_path(lang: String) -> String:
	return loc_dir().path_join(lang + ".json")


static func load_language_def(lang: String) -> Dictionary:
	return _load_json(language_def_path(lang), LANG_DEF_DEFAULTS)


static func save_language_def(lang: String, data: Dictionary) -> Error:
	return _save_json(language_def_path(lang), data)


## 下拉框里显示的语言名：语言定义里的 name，留空显示语言代码。
static func language_display_name(lang: String) -> String:
	var name := str(load_language_def(lang).get("name", ""))
	return name if not name.is_empty() else lang


## 主题原本的默认字体。
static func default_font() -> Font:
	if _base_font == null:
		var theme: Theme = load(THEME_PATH)
		if theme != null:
			_base_font = theme.default_font
	if _base_font == null:
		_base_font = ThemeDB.fallback_font
	return _base_font


## 某语言的字体（《幻想气象局.md》：使用该语言时自动应用该字体；留空不覆盖）。没有则返回 null。
## 虚构语言走“Unicode 原文的字体映射”：文字按 Unicode 录入，字形由字体的 cmap 决定；
## 字体里没有的字（数字、汉字等）回退到界面默认字体。
static func language_font(lang: String) -> Font:
	var path := str(load_language_def(lang).get("font", "")).strip_edges()
	if path.is_empty():
		return null
	var res_path := path if path.begins_with("res://") else ("res://" + path if not path.is_absolute_path() else path)
	# res:// 的字体走资源系统（pck 里的导入字体，开发与导出都能 load）；
	# duplicate 后挂回退链——导入资源是全局共享的，不能就地改它；
	# 绝对路径/数据根下的散字体走文件加载（load_dynamic_font 需要真实 OS 路径）。
	if res_path.begins_with("res://"):
		var loaded := load(res_path)
		if loaded is Font:
			var inst: FontFile = (loaded as FontFile).duplicate()
			inst.fallbacks = [default_font()]
			_font_cache[path] = inst
			return inst
	var abs_path := os_path(resolve_media_path(path))
	if abs_path.is_empty() or not FileAccess.file_exists(abs_path):
		_font_cache[path] = null
		return null
	var f := FontFile.new()
	var err := f.load_dynamic_font(abs_path)
	if err != OK:
		push_warning("语言 %s 的字体加载失败：%s" % [lang, path])
		_font_cache[path] = null
		return null
	f.fallbacks = [default_font()]
	_font_cache[path] = f
	return f


## 把界面语言的字体应用到主题（主界面与设置编辑器各自调用一次；没有字体则恢复默认）。
static func apply_ui_font(lang: String) -> void:
	var theme: Theme = load(THEME_PATH)
	if theme == null:
		return
	var f := language_font(lang)
	var base := default_font()
	theme.default_font = f if f != null else base
	theme.set_font("title_font", "Window", f if f != null else base)


# ———————— 显示名 ————————

## 城市显示名：所选语言的 cities.<id>，缺失回退 zh，仍缺失返回 ""（调用方自行回退）。
static func city_display_name(id: String, lang: String = DEFAULT_LANG) -> String:
	return _loc_lookup("cities", id, lang)


## 世界显示名：所选语言的 worlds.<id>，缺失回退 zh，仍缺失返回 ""。
static func world_display_name(id: String, lang: String = DEFAULT_LANG) -> String:
	return _loc_lookup("worlds", id, lang)


## 通用组查找（批B：历法月份名走 Localization 的 months.<id>，沿同类回退链）。
static func loc_text(group: String, key: String, lang: String) -> String:
	return _loc_lookup(group, key, lang)


## 世界历法条目里的规则（批B）：id 匹配且 rules 合法时返回归一化结果，否则 {}。
static func resolve_calendar_rules(world: Dictionary, want_id: String) -> Dictionary:
	if want_id.is_empty() or world.is_empty():
		return {}
	for bd in calendar_entries(world):
		if str(bd.get("id", "")) != want_id:
			continue
		var rules = bd.get("rules", null)
		if rules == null:
			return {}
		return CalendarRules.normalize(rules)
	return {}


# ———————— 锚定历 / 气候中核历（批J 批复：伪公历职责拆分）————————
## 锚定历：绝对公历锚定 + 公转校准（年均偏差 ≤0.1 太阳日才可勾选，勾选后月表锁定）；
##   世界锚定历唯一，定义整个换算框架（其余历法的 g 都按锚历框架日期解释）。
## 气候中核历：气候月份划分 + 种子日期基准（无闰月；月长方差 ≤ √年长/2；多个中核历月份数互异）；
##   世界气候中核历唯一（算种子），城市按 CSV 月数自动匹配中核历，跨中核历按「离元旦天数」换算。

const TIDAL_LOCK_LO := 0.8    # |自转/公转| ∈ [0.8, 1.25] → 潮汐锁定/半锁定：暂拒绝（0.0.3 再议特殊历法）
const TIDAL_LOCK_HI := 1.25
const ANCHOR_DRIFT_MAX := 0.1  # 锚定历年均偏差上限（太阳日/年，批复①）

static func calendar_entries(world: Dictionary) -> Array:
	if world.has("calendars"):
		return world.get("calendars", [])
	return world.get("base_dates", [])  # 迁移前兜底（自检夹具等内存构造）


static func is_anchor_cal(e: Dictionary) -> bool:
	return bool(e.get("anchor", false))


static func is_core_cal(e: Dictionary) -> bool:
	return bool(e.get("core", false))


## 太阳日长度（地球日）：|1/(1/自转 − 1/公转)|——金星 -243.025/224.701 → 116.75，水星 → 175.9。
static func solar_day_days(world: Dictionary) -> float:
	var orb := float(world.get("orbital_days", 365.2422))
	var rot := float(world.get("rotation_days", 0.99727))
	if orb <= 0.0 or rot == 0.0:
		return 1.0
	return absf(1.0 / (1.0 / rot - 1.0 / orb))


## 公转周期折成太阳日（回归年目标；恒星年/回归年之差属岁差，0.0.3 待办）。
## 潮汐锁定带内太阳日无定义（0.0.3 再议）——回退地球默认，避免门槛/警告出现 0 天目标。
static func orbital_year_solar(world: Dictionary) -> float:
	var orb := float(world.get("orbital_days", 365.2422))
	var rot := float(world.get("rotation_days", 0.99727))
	if orb <= 0.0 or rot == 0.0 or is_tidal_lock(world):
		return 365.2422
	return absf(orb / rot - 1.0)


static func tidal_lock_ratio(world: Dictionary) -> float:
	var orb := float(world.get("orbital_days", 365.2422))
	var rot := float(world.get("rotation_days", 0.99727))
	if orb <= 0.0:
		return 0.0
	return absf(rot / orb)


static func is_tidal_lock(world: Dictionary) -> bool:
	var r := tidal_lock_ratio(world)
	return r >= TIDAL_LOCK_LO and r <= TIDAL_LOCK_HI


## 世界锚定历：anchor_calendar 指向的 anchor 标记条目；空/缺失/非法 → 默认裁剪公历。
static func get_anchor_cal(world: Dictionary) -> Dictionary:
	var want := str(world.get("anchor_calendar", ""))
	if not want.is_empty():
		for e in calendar_entries(world):
			if str(e.get("id", "")) == want and is_anchor_cal(e):
				var n := CalendarRules.normalize(e.get("rules", {}))
				if not n.is_empty():
					return {"id": want, "rules": n, "is_default": false}
	var n2 := default_anchor_rules(world)
	return {"id": "", "rules": n2, "is_default": true}


## 世界气候中核历：world_core 指向的 core 标记条目；空/缺失/非法 → 默认 12 月均分。
static func get_world_core_cal(world: Dictionary, anchor_rules: Dictionary) -> Dictionary:
	var want := str(world.get("world_core", ""))
	if not want.is_empty():
		for e in calendar_entries(world):
			if str(e.get("id", "")) == want and is_core_cal(e):
				var n := CalendarRules.normalize(e.get("rules", {}))
				if not n.is_empty():
					return {"id": want, "rules": n, "is_default": false}
	var n2 := default_core_rules(world, anchor_rules)
	return {"id": "", "rules": n2, "is_default": true}


## 默认锚定历（批复⑤）：裁剪自现实公历——整月截断 + 余数并入尾月；目标 ≥365 保留公历置闰
## （365.2422 vs 公历均值 365.2425 偏差 0.0003）。anchor/g 同日 = 绝对公历恒等锚定。
static func default_anchor_rules(world: Dictionary) -> Dictionary:
	var target := orbital_year_solar(world)
	var months: Array = []
	if target >= 365.0:
		months = gregorian_month_spec()
	else:
		var total := maxi(1, int(round(target)))
		const FIXED := [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
		var acc := 0
		for k in 12:
			var L: int = FIXED[k]
			if acc + L <= total:
				months.append({"id": "m%d" % (k + 1), "days": L})
				acc += L
		if acc < total:
			months.append({"id": "mx", "days": total - acc})  # 余数尾月（批复⑤）
	return CalendarRules.normalize({
		"anchor": {"y": 2026, "m": 1, "d": 1, "g": {"y": 2026, "m": 1, "d": 1}},
		"months": months,
	})


## 默认气候中核历（批复③）：按太阳日数量绝对均分 12 个月（余数天从第一个月逐月 +1）；
## 年首绑锚定历年首（g = 锚历框架的「锚历锚年」1 月 1 日）。目标 < 12 太阳日 → 空（需自建中核历）。
static func default_core_rules(world: Dictionary, anchor_rules: Dictionary) -> Dictionary:
	var target := orbital_year_solar(world)
	if target < 12.0:
		return {}
	var total := int(round(target))
	var base := int(floor(float(total) / 12.0))
	var extra := total - base * 12
	var months: Array = []
	for k in 12:
		months.append({"id": "m%d" % (k + 1), "days": base + (1 if k < extra else 0)})
	var gy := 2026
	if not anchor_rules.is_empty():
		gy = int(anchor_rules.anchor.y)  # 锚历锚年（显示年号）——中核历年号与锚历对齐
	return CalendarRules.normalize({
		"anchor": {"y": gy, "m": 1, "d": 1, "g": {"y": gy, "m": 1, "d": 1}},
		"months": months,
	})


## 锚定历门槛（批复：勾选硬性条件）：年均偏差（太阳日/年）≤ 0.1。空串 = 通过。
static func anchor_gate(world: Dictionary, rules: Dictionary) -> String:
	if rules.is_empty():
		return "规则非法"
	var mean := CalendarRules._mean_year_len(rules)
	var target := orbital_year_solar(world)
	var dev := absf(mean - target)
	if dev > ANCHOR_DRIFT_MAX:
		return "年均 %.4f 天 vs 公转 %.4f 天，偏差 %.4f 超过 %.1f 天/年" % [mean, target, dev, ANCHOR_DRIFT_MAX]
	return ""


## 中核历月长方差（批复口径：**平均每个月的日期方差**——各月理论均值的人口方差，除以月数）。
static func core_month_variance(rules: Dictionary) -> float:
	var lens := CalendarRules.month_mean_lengths(rules)
	if lens.is_empty():
		return 0.0
	var acc := 0.0
	for v in lens:
		acc += float(v)
	var mu := acc / lens.size()
	var s := 0.0
	for v in lens:
		s += (float(v) - mu) * (float(v) - mu)
	return s / lens.size()


## 气候中核历门槛（批复②③）：无闰月；月长方差 ≤ √年长/2；与其他中核历月份数互异。空串 = 通过。
static func core_gate(world: Dictionary, rules: Dictionary, exclude_id: String) -> String:
	if rules.is_empty():
		return "规则非法"
	if (rules.inserts as Array).size() > 0:
		return "含插入月——气候中核历不允许任何闰月"
	var lens := CalendarRules.month_mean_lengths(rules)
	var mean := CalendarRules._mean_year_len(rules)
	var limit := sqrt(mean) * 0.5
	var variance := core_month_variance(rules)
	if variance > limit:
		return "月长方差 %.2f 超限（上限 √%.2f/2 ≈ %.2f）——月长离均值太远的历法没资格做气候中核历" % [variance, mean, limit]
	var n := lens.size()
	for e in calendar_entries(world):
		if str(e.get("id", "")) == exclude_id or not is_core_cal(e):
			continue
		var n2 := CalendarRules.normalize(e.get("rules", {}))
		if n2.is_empty():
			continue
		if CalendarRules.month_mean_lengths(n2).size() == n:
			return "与中核历「%s」月份数相同（%d 月）——多个中核历的月份数必须互异" % [str(e.get("id", "")), n]
	return ""


## 城市气候中核历匹配（批J）：CSV 月数 → 月数相同的中核历（世界中核历优先）。
static func match_city_core(world: Dictionary, n_months: int) -> Dictionary:
	var anchor := get_anchor_cal(world)
	var core := get_world_core_cal(world, anchor["rules"])
	var cands: Array = []
	if not (core["rules"] as Dictionary).is_empty():
		cands.append({"id": str(core["id"]), "rules": core["rules"], "is_world": true})
	for e in calendar_entries(world):
		if not is_core_cal(e):
			continue
		var eid := str(e.get("id", ""))
		var n := CalendarRules.normalize(e.get("rules", {}))
		if n.is_empty():
			continue
		var dup := false
		for c in cands:
			if str(c["id"]) == eid:
				dup = true
		if not dup:
			cands.append({"id": eid, "rules": n, "is_world": false})
	for c in cands:
		if CalendarRules.month_mean_lengths(c["rules"]).size() == n_months:
			return {"ok": true, "msg": "", "id": str(c["id"]), "rules": c["rules"],
				"is_world": bool(c["is_world"]), "core_id": str(core["id"]),
				"core_rules": core["rules"]}
	return {"ok": false,
		"msg": "没有 %d 月的气候中核历——请在「历法」页创建并勾选气候中核历" % n_months,
		"id": "", "rules": {}, "is_world": false, "core_id": str(core["id"]),
		"core_rules": core["rules"]}


## 引擎/帧上下文（批J）：世界锚历 + 分区/种子中核历的换算常数。
## part_base = 分区历法 day 0 的绝对公历日；seed_base = 种子历法 day 0 的绝对公历日；
## y_off = 分区年号 → 种子年号（各自年首绑锚历框架年首；锚历本体年号 = 框架年号，偏移 0）。
static func engine_frame(world: Dictionary, n_months: int) -> Dictionary:
	var m := match_city_core(world, n_months)
	var anchor := get_anchor_cal(world)
	var ar: Dictionary = anchor["rules"]
	var ag_days := AbsoluteCycles.days_from_civil(int(ar.g.y), int(ar.g.m), int(ar.g.d))
	var out := {
		"anchor_rules": ar, "anchor_id": str(anchor["id"]), "anchor_g_days": ag_days,
		"part": {}, "part_g_ad": 0, "part_base": 0,
		"seed_rules": {}, "seed_base": 0, "y_off": 0, "seed_same": true,
		"core_id": str(m["core_id"]), "match_ok": true, "match_msg": "",
		"match_id": str(m["id"]), "match_is_world": bool(m["is_world"]),
	}
	var part: Dictionary = m["rules"]
	if not m["ok"] or part.is_empty():
		out["match_ok"] = false
		out["match_msg"] = str(m["msg"])
		return out  # 分区缺失：引擎走公历兜底，状态行报错
	out["part"] = part
	var pid := str(m["id"])
	var part_is_anchor := str(anchor["id"]) != "" and str(anchor["id"]) == pid
	if part_is_anchor:
		out["part_g_ad"] = 0
		out["part_base"] = ag_days
	else:
		var pg: Dictionary = part.g
		var pg_ad := CalendarRules.date_to_day(ar, int(pg.y), int(pg.m), int(pg.d))
		out["part_g_ad"] = pg_ad
		out["part_base"] = pg_ad + ag_days
	var sr: Dictionary = m["core_rules"]
	var sid := str(m["core_id"])
	if not sr.is_empty():
		var core_is_anchor := sid != "" and sid == str(anchor["id"])
		var s_base := ag_days
		if not core_is_anchor:
			var cg: Dictionary = sr.g
			s_base = CalendarRules.date_to_day(ar, int(cg.y), int(cg.m), int(cg.d)) + ag_days
		out["seed_rules"] = sr
		out["seed_base"] = s_base
		out["seed_same"] = sid == pid or (sid == "" and pid == "")
		if not out["seed_same"]:
			# 年号对应：各自年首绑框架年首；锚历本体年号即框架年号（偏移 0）
			var p_off := 0
			if not part_is_anchor:
				p_off = int(part.g.y) - int(part.anchor.y)
			var s_off := 0
			if not core_is_anchor:
				s_off = int(sr.g.y) - int(sr.anchor.y)
			out["y_off"] = p_off - s_off
	return out


## 显示历法 g（锚历框架日期）→ 锚历天数常数：显示天数 = 锚历天数 − 该常数。
## 锚历本体（g 为绝对公历日期）作显示历法时直接以帧原点计——常数 0。
static func display_g_ad(anchor_rules: Dictionary, rules: Dictionary, is_anchor := false) -> int:
	if rules.is_empty() or anchor_rules.is_empty() or is_anchor:
		return 0
	var g: Dictionary = rules.g
	return CalendarRules.date_to_day(anchor_rules, int(g.y), int(g.m), int(g.d))


## 读 JSON 并与默认骨架合并。文件里缺的键取默认值——**容器类默认值必须深拷贝**：
## 常量容器在运行期是只读的，直接引用会让缺键字段改不动（改写被静默拒绝并报错）。
static func _load_json(path: String, defaults: Dictionary) -> Dictionary:
	var out := {}
	for k in defaults:
		out[k] = _writable(defaults[k])
	if not FileAccess.file_exists(path):
		return out
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return out
	var parsed = JSON.parse_string(f.get_as_text())
	if typeof(parsed) != TYPE_DICTIONARY:
		return out
	return _complete_json(parsed, defaults, out)


## 解析结果 + 默认骨架 → 补全的可写字典（内容包来源的文件同样补全）。
static func _complete_json(parsed: Dictionary, defaults: Dictionary, out := {}) -> Dictionary:
	if out.is_empty():
		for k in defaults:
			out[k] = _writable(defaults[k])
	for k in defaults:
		if parsed.has(k) and _type_ok(parsed[k], defaults[k]):
			out[k] = parsed[k]
	return out


static func _save_json(path: String, data: Dictionary) -> Error:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(data, "\t") + "\n")
	return f.get_error()


static func _type_ok(v, ref) -> bool:
	match typeof(ref):
		TYPE_FLOAT, TYPE_INT:
			return typeof(v) == TYPE_FLOAT or typeof(v) == TYPE_INT
		TYPE_STRING:
			return typeof(v) == TYPE_STRING
		TYPE_DICTIONARY:
			return typeof(v) == TYPE_DICTIONARY
		TYPE_ARRAY:
			return typeof(v) == TYPE_ARRAY
	return true


## 常量容器 → 可写的深拷贝；标量原样返回。
static func _writable(v: Variant) -> Variant:
	if typeof(v) == TYPE_DICTIONARY or typeof(v) == TYPE_ARRAY:
		return v.duplicate(true)
	return v


# ———————— 重命名（批D 批复：引用同步——改 id 时所有引用者一起改）——————
## 引用边：世界 ← 城市 world / Maps 目录 / 附属文件名；城市 ← Climate 文件名 / 势力成员 /
## 偏好（default_city/last_city）；历法 ← 城市 calendar/calendar_alt / 势力 / 节日条目 cal；
## 节日列表 ← 城市 festivals / 势力 festivals；势力 ← （未来的城市 faction 字段，前瞻兼容）。
## 显示名键（worlds/cities/festivals/factions 组）随 id 一并改名。

static func _rename_loc_key(group: String, old_id: String, new_id: String) -> void:
	for lang in list_languages():
		var res := load_localization_file(loc_path(lang))
		var entries: Dictionary = res.data.get(group, {})
		if typeof(entries) != TYPE_DICTIONARY or not entries.has(old_id):
			continue
		entries[new_id] = entries[old_id]
		entries.erase(old_id)
		res.data[group] = entries
		save_localization_file(loc_path(lang), res.data)
	invalidate_localization_cache()


static func rename_world(old_id: String, new_id: String) -> Error:
	if new_id.is_empty() or old_id == new_id:
		return ERR_INVALID_PARAMETER
	var ids := list_world_ids()
	if not ids.has(old_id):
		return ERR_DOES_NOT_EXIST
	if ids.has(new_id):
		return ERR_ALREADY_EXISTS
	var dir := DirAccess.open(worlds_dir())
	for suffix in [".json", ".phenomena.json", ".festivals.json", ".factions.json"]:
		var src := worlds_dir().path_join(old_id + suffix)
		if FileAccess.file_exists(src):
			var err := dir.rename(old_id + suffix, new_id + suffix)
			if err != OK:
				return err
	var maps_old := maps_dir().path_join(old_id)
	if DirAccess.dir_exists_absolute(maps_old):
		var merr := DirAccess.rename_absolute(SettingsStore.os_path(maps_old),
				SettingsStore.os_path(maps_dir().path_join(new_id)))
		if merr != OK:
			return merr
	for cid in list_city_ids():
		var cd := load_city(cid)
		if str(cd.get("world", "")) == old_id:
			cd["world"] = new_id
			save_city(cid, cd)
	_rename_loc_key("worlds", old_id, new_id)
	return OK


static func rename_city(old_id: String, new_id: String) -> Error:
	if new_id.is_empty() or old_id == new_id:
		return ERR_INVALID_PARAMETER
	if not list_city_ids().has(old_id):
		return ERR_DOES_NOT_EXIST
	if list_city_ids().has(new_id):
		return ERR_ALREADY_EXISTS
	var csv_err := DirAccess.open(climate_dir()).rename(old_id + ".csv", new_id + ".csv")
	if csv_err != OK:
		return csv_err
	# 旧 .import 桩随源文件作废（importer=keep 不参与导入管线）
	DirAccess.remove_absolute(climate_dir().path_join(old_id + ".csv.import"))
	var json_err := DirAccess.open(cities_dir()).rename(old_id + ".json", new_id + ".json")
	if json_err != OK:
		return json_err
	for wid in list_world_ids():
		var fdata := load_world_factions(wid)
		var changed := false
		for fid in fdata.get("factions", {}).keys():
			var f: Dictionary = fdata["factions"][fid]
			var cities: Array = f.get("cities", [])
			if cities.has(old_id):
				cities[cities.find(old_id)] = new_id  # 保序替换
				f["cities"] = cities
				changed = true
		if changed:
			save_world_factions(wid, fdata)
	var prefs := load_preferences()
	var touched := false
	if str(prefs.get("default_city", "")) == old_id:
		prefs["default_city"] = new_id
		touched = true
	if str(prefs.get("last_city", "")) == old_id:
		prefs["last_city"] = new_id
		touched = true
	if touched:
		save_preferences(prefs)
	_rename_loc_key("cities", old_id, new_id)
	return OK


static func rename_calendar(world_id: String, old_id: String, new_id: String) -> Error:
	if new_id.is_empty() or old_id == new_id:
		return ERR_INVALID_PARAMETER
	var w := load_world(world_id)
	if w.is_empty():
		return ERR_DOES_NOT_EXIST
	var ids: Array = []
	for bd in calendar_entries(w):
		ids.append(str(bd.get("id", "")))
	if not ids.has(old_id):
		return ERR_DOES_NOT_EXIST
	if ids.has(new_id):
		return ERR_ALREADY_EXISTS
	for bd in calendar_entries(w):
		if str(bd.get("id", "")) == old_id:
			bd["id"] = new_id
	if str(w.get("anchor_calendar", "")) == old_id:
		w["anchor_calendar"] = new_id
	if str(w.get("world_core", "")) == old_id:
		w["world_core"] = new_id
	save_world(world_id, w)
	for cid in list_city_ids():
		var cd := load_city(cid)
		if str(cd.get("world", "")) != world_id:
			continue
		var changed := false
		if str(cd.get("calendar", "")) == old_id:
			cd["calendar"] = new_id
			changed = true
		if str(cd.get("calendar_alt", "")) == old_id:
			cd["calendar_alt"] = new_id
			changed = true
		if changed:
			save_city(cid, cd)
	var fdata := load_world_factions(world_id)
	var fchanged := false
	for fid in fdata.get("factions", {}).keys():
		var f: Dictionary = fdata["factions"][fid]
		if str(f.get("calendar", "")) == old_id:
			f["calendar"] = new_id
			fchanged = true
		if str(f.get("calendar_alt", "")) == old_id:
			f["calendar_alt"] = new_id
			fchanged = true
	if fchanged:
		save_world_factions(world_id, fdata)
	var fest := load_world_festivals(world_id)
	var echanged := false
	for lid in fest.get("lists", {}).keys():
		var entries: Array = fest["lists"][lid]
		for e in entries:
			if str(e.get("cal", "")) == old_id:
				e["cal"] = new_id
				echanged = true
	if echanged:
		save_world_festivals(world_id, fest)
	return OK


static func rename_festival_list(world_id: String, old_id: String, new_id: String) -> Error:
	if new_id.is_empty() or old_id == new_id:
		return ERR_INVALID_PARAMETER
	var fest := load_world_festivals(world_id)
	var lists: Dictionary = fest.get("lists", {})
	if not lists.has(old_id):
		return ERR_DOES_NOT_EXIST
	if lists.has(new_id):
		return ERR_ALREADY_EXISTS
	lists[new_id] = lists[old_id]
	lists.erase(old_id)
	fest["lists"] = lists
	save_world_festivals(world_id, fest)
	for cid in list_city_ids():
		var cd := load_city(cid)
		if str(cd.get("world", "")) != world_id:
			continue
		var arr: Array = cd.get("festivals", [])
		if arr.has(old_id):
			arr[arr.find(old_id)] = new_id
			cd["festivals"] = arr
			save_city(cid, cd)
	var fdata := load_world_factions(world_id)
	var fchanged := false
	for fid in fdata.get("factions", {}).keys():
		var f: Dictionary = fdata["factions"][fid]
		var arr: Array = f.get("festivals", [])
		if arr.has(old_id):
			arr[arr.find(old_id)] = new_id
			f["festivals"] = arr
			fchanged = true
	if fchanged:
		save_world_factions(world_id, fdata)
	return OK


static func rename_faction(world_id: String, old_id: String, new_id: String) -> Error:
	if new_id.is_empty() or old_id == new_id:
		return ERR_INVALID_PARAMETER
	var fdata := load_world_factions(world_id)
	var factions: Dictionary = fdata.get("factions", {})
	if not factions.has(old_id):
		return ERR_DOES_NOT_EXIST
	if factions.has(new_id):
		return ERR_ALREADY_EXISTS
	factions[new_id] = factions[old_id]
	factions.erase(old_id)
	fdata["factions"] = factions
	save_world_factions(world_id, fdata)
	# 前瞻兼容：城市侧 faction 字段（未来势力实体下发的覆盖标记）一并同步
	for cid in list_city_ids():
		var cd := load_city(cid)
		if str(cd.get("world", "")) == world_id and str(cd.get("faction", "")) == old_id:
			cd["faction"] = new_id
			save_city(cid, cd)
	_rename_loc_key("factions", old_id, new_id)
	return OK

## 节日条目重命名（批D 批复第四本名）：全列表扫描改 id + festivals 本地化键同步。
## 各列表的重复条目（并集去重语义下的同一节日）一起改。
static func rename_festival_entry(world_id: String, old_id: String, new_id: String) -> Error:
	if new_id.is_empty() or old_id == new_id:
		return ERR_INVALID_PARAMETER
	var fest := load_world_festivals(world_id)
	var lists: Dictionary = fest.get("lists", {})
	var found := false
	for lid in lists.keys():
		for e in lists[lid]:
			if str(e.get("id", "")) == new_id:
				return ERR_ALREADY_EXISTS
	for lid in lists.keys():
		var entries: Array = lists[lid]
		for e in entries:
			if str(e.get("id", "")) == old_id:
				e["id"] = new_id
				found = true
	if not found:
		return ERR_DOES_NOT_EXIST
	save_world_festivals(world_id, fest)
	_rename_loc_key("festivals", old_id, new_id)
	return OK


# ———————— 资源库（批D 批复：属性/引用情况查询，重命名与删除不出错，分组标记）——————
## 分组标记存 Worlds/<世界>.resources.json（{"tags": {"<kind>:<id>": [组名…]}}）；
## 引用情况由 resource_index 现算（不落盘，永不失真）。

const RESOURCES_DEFAULTS := {"tags": {}}


static func resources_path(world_id: String) -> String:
	return worlds_dir().path_join(world_id + ".resources.json")


static func load_world_resources(world_id: String) -> Dictionary:
	var t2 := FfwPacks.read_data_text("Worlds/%s.resources.json" % world_id)
	if t2 != "":
		var parsed = JSON.parse_string(t2)
		if typeof(parsed) == TYPE_DICTIONARY:
			return _complete_json(parsed, RESOURCES_DEFAULTS)
	return _load_json(resources_path(world_id), RESOURCES_DEFAULTS)


static func save_world_resources(world_id: String, data: Dictionary) -> Error:
	if not data.has("tags") or typeof(data["tags"]) != TYPE_DICTIONARY:
		push_error("save_world_resources 拒绝写入：数据缺少 tags 字典（%s）" % resources_path(world_id))
		return ERR_INVALID_DATA
	return _save_json(resources_path(world_id), data)


static func set_resource_tags(world_id: String, ref_key: String, tags: Array) -> Error:
	var res := load_world_resources(world_id)
	var tg: Dictionary = res.get("tags", {})
	var clean: Array = []
	for x in tags:
		var s := str(x).strip_edges()
		if not s.is_empty():
			clean.append(s)
	if clean.is_empty():
		tg.erase(ref_key)
	else:
		tg[ref_key] = clean
	res["tags"] = tg
	return save_world_resources(world_id, res)


## 资源索引（批D 批复）：世界全部可命名/可删除实体 + 谁引用了它。
## 行 = {"kind", "id", "key", "refs": [{"kind", "id"}…], "note"}。
static func resource_index(world_id: String) -> Array:
	var out: Array = []
	if not list_world_ids().has(world_id):
		return out
	var w := load_world(world_id)
	var cities := {}
	var factions := {}
	var fest_lists := {}
	var fest_entries := {}
	for cid in list_city_ids():
		var cd := load_city(cid)
		if str(cd.get("world", "")) == world_id:
			cities[str(cid)] = cd
	var fac_all := load_world_factions(world_id)
	for fid in fac_all.get("factions", {}).keys():
		factions[str(fid)] = fac_all["factions"][fid]
	var fest := load_world_festivals(world_id)
	for lid in fest.get("lists", {}).keys():
		fest_lists[str(lid)] = fest["lists"][lid]
		for e in fest["lists"][lid]:
			fest_entries[str(e.get("id", ""))] = {"list": str(lid), "cal": str(e.get("cal", "")),
					"mid": str(e.get("mid", "")), "d": int(e.get("d", 1))}
	var cb_id := str(w.get("anchor_calendar", ""))
	var wc_id := str(w.get("world_core", ""))
	for bd in calendar_entries(w):
		var cid := str(bd.get("id", ""))
		var refs: Array = []
		for cid2 in cities:
			var cd: Dictionary = cities[cid2]
			if str(cd.get("calendar", "")) == cid or str(cd.get("calendar_alt", "")) == cid:
				refs.append({"kind": "city", "id": cid2})
		for fid in factions:
			var f: Dictionary = factions[fid]
			if str(f.get("calendar", "")) == cid or str(f.get("calendar_alt", "")) == cid:
				refs.append({"kind": "faction", "id": fid})
		for lid in fest_lists:
			for e in fest_lists[lid]:
				if str(e.get("cal", "")) == cid:
					refs.append({"kind": "fentry", "id": str(e.get("id", ""))})
		var note := "greg"
		if typeof(bd.get("rules", null)) == TYPE_DICTIONARY:
			note = "rules"
		if is_anchor_cal(bd):
			note += "+锚"
		if is_core_cal(bd):
			note += "+核"
		if cid == cb_id:
			note += "@世界锚定"
		if cid == wc_id:
			note += "@世界中核"
		out.append({"kind": "calendar", "id": cid, "key": "calendar:" + cid,
				"refs": refs, "note": note})
	for lid in fest_lists:
		var refs: Array = []
		for cid2 in cities:
			if (cities[cid2].get("festivals", []) as Array).has(lid):
				refs.append({"kind": "city", "id": cid2})
		for fid in factions:
			if (factions[fid].get("festivals", []) as Array).has(lid):
				refs.append({"kind": "faction", "id": fid})
		out.append({"kind": "felist", "id": str(lid), "key": "felist:" + str(lid),
				"refs": refs, "note": "%d" % (fest_lists[lid] as Array).size()})
	for eid in fest_entries.keys():
		var fe: Dictionary = fest_entries[eid]
		out.append({"kind": "fentry", "id": eid, "key": "fentry:" + eid,
				"refs": [{"kind": "felist", "id": fe["list"]}],
				"note": "%s·%s·%d" % [fe["cal"], fe["mid"], fe["d"]]})
	for fid in factions:
		var refs: Array = []
		for mc in factions[fid].get("cities", []):
			refs.append({"kind": "city", "id": str(mc)})
		out.append({"kind": "faction", "id": fid, "key": "faction:" + fid,
				"refs": refs, "note": ""})
	for cid in cities:
		var refs: Array = []
		for fid in factions:
			if (factions[fid].get("cities", []) as Array).has(cid):
				refs.append({"kind": "faction", "id": fid})
		out.append({"kind": "city", "id": cid, "key": "city:" + cid,
				"refs": refs, "note": str(cities[cid].get("calendar", ""))})
	return out


## 删除守护（批D 批复「方便不出错地删除」）：仍有引用的实体拒绝删除。
static func delete_festival_list(world_id: String, list_id: String) -> Error:
	var fest := load_world_festivals(world_id)
	var lists: Dictionary = fest.get("lists", {})
	if not lists.has(list_id):
		return ERR_DOES_NOT_EXIST
	for cid in list_city_ids():
		var cd := load_city(cid)
		if str(cd.get("world", "")) == world_id and (cd.get("festivals", []) as Array).has(list_id):
			return ERR_BUSY
	var fac_all := load_world_factions(world_id)
	for fid in fac_all.get("factions", {}).keys():
		if (fac_all["factions"][fid].get("festivals", []) as Array).has(list_id):
			return ERR_BUSY
	lists.erase(list_id)
	fest["lists"] = lists
	return save_world_festivals(world_id, fest)


## 节日条目删除：从所有列表移除该 id 的条目（本地化名保留——名称可复用/查历史）。
static func delete_festival_entry(world_id: String, entry_id: String) -> Error:
	var fest := load_world_festivals(world_id)
	var lists: Dictionary = fest.get("lists", {})
	var found := false
	for lid in lists.keys():
		var entries: Array = lists[lid]
		var kept: Array = []
		for e in entries:
			if str(e.get("id", "")) == entry_id:
				found = true
			else:
				kept.append(e)
		lists[lid] = kept
	if not found:
		return ERR_DOES_NOT_EXIST
	fest["lists"] = lists
	return save_world_festivals(world_id, fest)


static func delete_faction(world_id: String, faction_id: String) -> Error:
	var fdata := load_world_factions(world_id)
	var factions: Dictionary = fdata.get("factions", {})
	if not factions.has(faction_id):
		return ERR_DOES_NOT_EXIST
	factions.erase(faction_id)
	fdata["factions"] = factions
	return save_world_factions(world_id, fdata)


static func delete_calendar(world_id: String, cal_id: String) -> Error:
	var w := load_world(world_id)
	if str(w.get("anchor_calendar", "")) == cal_id or str(w.get("world_core", "")) == cal_id:
		return ERR_BUSY  # 世界锚定历/世界中核历不可删——先在世界页换选或在历法页取消勾选
	var idx := -1
	var arr: Array = calendar_entries(w)
	for i in arr.size():
		if str(arr[i].get("id", "")) == cal_id:
			idx = i
	if idx < 0:
		return ERR_DOES_NOT_EXIST
	for cid in list_city_ids():
		var cd := load_city(cid)
		if str(cd.get("world", "")) == world_id and (
				str(cd.get("calendar", "")) == cal_id or str(cd.get("calendar_alt", "")) == cal_id):
			return ERR_BUSY
	var fac_all := load_world_factions(world_id)
	for fid in fac_all.get("factions", {}).keys():
		var f: Dictionary = fac_all["factions"][fid]
		if str(f.get("calendar", "")) == cal_id or str(f.get("calendar_alt", "")) == cal_id:
			return ERR_BUSY
	for lid in load_world_festivals(world_id).get("lists", {}).keys():
		for e in load_world_festivals(world_id)["lists"][lid]:
			if str(e.get("cal", "")) == cal_id:
				return ERR_BUSY
	arr.remove_at(idx)
	if w.has("base_dates"):
		w["base_dates"] = arr
	else:
		w["calendars"] = arr
	return save_world(world_id, w)
