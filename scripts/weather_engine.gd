class_name WeatherEngine
extends RefCounted
## v0.0.1-m3 天气引擎：**月度确定性生成** + 日查询。
##
## —— 生成顺序（批复：所在月份的每天先预生成，评分筛选以此为前置结构）——
## month_report() 一次生成整月：
##   1. 雨日布局：rain_days（raint）锁定雨日数量——发生口径“降水量>0 即雨日”
##   2. 降水量分配：日独立量 与 rmean 总量对账 按 monthly_total_strength 插值
##   3. 温度距平：日种子原始噪声 与 低频平滑项 按 month_smoothing 插值；
##      距平按 monthly_total_strength 做零和收敛——“凑齐月积温”
##   4. 雪：冷期雨日按 snow_days/raint 比例转雪
##   5. 露点中介（已采纳）：月尺度 T+RH→露点；日尺度 RH=f(当日温标, 露点)
## day_report() 从缓存读取当日条目。
##
## —— 种子（WorldRng，三层）——
## 年度种子：年温度距平 ±1℃、年降水比 1±0.15（“每个年份同期会有波动”）
## 月度种子：月温度距平 ±1℃ + 雨日布局（现象分配待现象期接入）
## 日期种子：日噪声原始项、天空分类、雪判定
##
## —— 世界参数消费 ——
## month_temp_sigma / month_smoothing / monthly_total_strength
## （axial_tilt_deg、day_hours、phenomena_spread_days、annual_compensation 暂未消费）
##
## —— 城市图表随机（m3.5 批复：宏观柏林面，城市按经纬度读高度）——
## 温度面 → 站点温度偏置 ±1.5℃；降水比面 → 年降水比偏置 ±0.10。
## 与旧 city_noise（未按面 id 修饰）相比，面种子经十六进制 id 插入，可与现象面区分。
##
## —— 随机评分筛选（硬否决前置→方案一择优）尚未实装，月度预生成即其前置结构。

enum SkyKind { SUNNY, CLOUDY, RAINY }

# —— 日照 → 晴/阴标定（雨天由 raint 布局锁定，不在此列）——
const SUNNY_BASE := 2.0   # p(晴) = (日日照 - SUNNY_BASE) / SUNNY_DIV，仅对非雨日
const SUNNY_DIV := 9.0
const SUNNY_MIN := 0.10
const SUNNY_MAX := 0.75

# —— 年度/月度差异幅度（批复：每年每月相比同期有波动）——
const YEAR_TEMP_SIGMA := 1.0      # 年温度距平 σ（℃）
const YEAR_PRECIP_SIGMA := 0.15   # 年降水比 σ（±15%，钳制 0.6..1.5）
const MONTH_TEMP_SIGMA := 1.0     # 月温度距平 σ（℃）
const NOISE_TEMP_SCALE := 1.5     # 城市噪点 → 站点温度偏置（℃）
const SNOW_TEMP_MAX := 1.0        # 日低温低于此值时雨才可能成雪（℃）

var climate: ClimateData
var world_id := ""
var world := {}   # Worlds/<id>.json（缺省字段走骨架默认）
var city := {}    # Cities/<id>.json（lati/long 用于城市噪点）
var part := {}        # 分区历法（城市匹配的气候中核历，归一化 rules）；空 = 公历兜底轨道
var anchorr := {}     # 世界锚定历 rules（换算帧基准，批J）
var part_g_ad := 0    # 分区历法 g（锚历框架日期）的锚历天数常数：分区天数 = 锚历天数 − 该值
var part_base := 0    # 分区历法 day 0 的绝对公历日
var seedr := {}       # 世界气候中核历 rules（种子日期基准，批J 批复）
var seed_base := 0    # 种子历法 day 0 的绝对公历日
var seed_y_off := 0   # 分区年号 → 种子年号（各自年首绑锚历框架年首）
var seed_same := true # 分区与种子同一历法（免 doy 换算）
var match_ok := true  # 城市按 CSV 月数匹配中核历的结果（false = 状态行报错，公历兜底）
var match_msg := ""
var core_id := ""     # 世界气候中核历 id（诊断显示）
var _month_cache := {}  # "y|entry" -> month_report


func _init(climate_data: ClimateData = null, world_id := "", world := {}, city := {},
		frame: Dictionary = {}) -> void:
	climate = climate_data
	self.world_id = world_id
	self.world = world
	self.city = city
	part = frame.get("part", {})
	anchorr = frame.get("anchor_rules", {})
	part_g_ad = int(frame.get("part_g_ad", 0))
	part_base = int(frame.get("part_base", 0))
	seedr = frame.get("seed_rules", {})
	seed_base = int(frame.get("seed_base", 0))
	seed_y_off = int(frame.get("y_off", 0))
	seed_same = bool(frame.get("seed_same", true))
	match_ok = bool(frame.get("match_ok", true))
	match_msg = str(frame.get("match_msg", ""))
	core_id = str(frame.get("core_id", ""))


func _cal_valid() -> bool:
	return not part.is_empty() and part.has("months")


## 该 entry 的气候列：历法轨道=climate_column（插入月继承 after 月，批复 1）；公历兜底=月序本身。
func _col(entry: Dictionary) -> int:
	return part_col(str(entry.id), int(entry.mi))


## 主界面月面板/逐日路由用的分区气候列。
func part_col(id: String, mi: int) -> int:
	return CalendarRules.climate_column(part, id) if _cal_valid() else mi


## 绝对 unix 秒 → 分区历法日期（主界面逐日路由用）；分区历法为空 → {}（公历兜底轨道）。
func partition_date(abs_unix: int) -> Dictionary:
	if not _cal_valid():
		return {}
	var ad := CalendarRules.day_from_unix(anchorr, abs_unix)
	return CalendarRules.day_to_date(part, ad - part_g_ad)


## 分区历法日期 → **绝对公历日**（现实 unix 天数）。种子与平滑噪声都绑在这里：
## 同一现实时刻全世界同一天气（批F 批复）；城市用其他中核历时按「离元旦天数」
## 换算到世界气候中核历再取种子日期（批J 批复：跨中核历气候连贯）。
func _abs_unix_day(year: int, entry: Dictionary, d: int) -> int:
	if _cal_valid():
		var rel := CalendarRules.date_to_day_id(part, year, str(entry.id), d)
		if rel < 0:
			return 0
		if seed_same or seedr.is_empty():
			return rel + part_base
		var doy := rel - CalendarRules.year_start_day(part, year)
		var wday := CalendarRules.year_start_day(seedr, year + seed_y_off) + doy
		return wday + seed_base
	return AbsoluteCycles.days_from_civil(year, int(entry.mi), d)


func _day_number(year: int, entry: Dictionary, d: int) -> int:
	return _abs_unix_day(year, entry, d)


## 三层种子：全部由绝对公历日直构（年键=该伪公历年首日的绝对日）。
func _day_seeds(year: int, entry: Dictionary, d: int) -> Dictionary:
	var nc := WorldRng.name_code(world_id)
	var abs_d := _abs_unix_day(year, entry, d)
	var abs_m := _abs_unix_day(year, entry, 1)
	var abs_y := _abs_unix_day(year, _first_entry(year), 1)
	return {
		"year_seed": hash("%d|%d|%d" % [nc, abs_y, 1]),
		"month_seed": hash("%d|%d|%d" % [nc, abs_m, 2]),
		"day_seed": hash("%d|%d|%d" % [nc, abs_d, 3]),
	}


## 伪公历年首条目（年种子键）。
func _first_entry(year: int) -> Dictionary:
	if _cal_valid():
		var act := CalendarRules.active_months(part, year)
		return act[0] if not act.is_empty() else {"id": "_y", "mi": 1, "insert": false, "days": 1}
	return {"id": "_y", "mi": 1, "insert": false, "days": 1}


## year+month（公历）或 year+entry_id（历法，含插入月）→ 生成条目。
func _resolve_entry(year: int, month: int, entry_id := "") -> Dictionary:
	if _cal_valid():
		for e in CalendarRules.layout(part, year):
			if (not entry_id.is_empty() and str(e.id) == entry_id) \
					or (entry_id.is_empty() and int(e.mi) == month):
				return e
		return {"id": str(month), "mi": maxi(month, 1), "insert": false, "days": 0}
	return {"id": str(month), "mi": month, "insert": false, "days": _days_in_month(year, month)}


## 生成某一天的完整预报（同一天多次调用结果一致；整月共享一次月度生成）。
## 历法轨道下 entry_id 指定月份/插入月 id（插入月 days 可短至 1，日参数受其钳制）。
func day_report(year: int, month: int, day: int, entry_id := "") -> Dictionary:
	if climate == null:
		return {
			"sky": SkyKind.SUNNY, "snow": false, "high": NAN, "low": NAN,
			"rain_prob": NAN, "precip_mm": 0.0, "sun_daily": NAN, "humidity": NAN,
			"seed_key": "%04d-%02d-%02d" % [year, month, day],
		}
	var entry := _resolve_entry(year, month, entry_id)
	var mr := month_report(year, month, entry_id)
	var idx := clampi(day, 1, mr["days"]) - 1
	var e: Dictionary = mr["day_entries"][idx]
	var seed_key := "%04d-%02d-%02d" % [year, month, day]
	if _cal_valid():
		var who := entry_id
		if who.is_empty():
			who = str(int(entry.mi))
		seed_key = "%d|%s|%d" % [year, who, day]
	return {
		"sky": e["sky"],
		"snow": e["snow"],
		"high": e["high"],
		"low": e["low"],
		"rain_prob": mr["rain_prob"],       # 当月雨日占比（0..1）——确定性世界的“降雨可能”口径
		"precip_mm": e["precip_mm"],
		"wind": e["wind"],
		"sun_daily": _blend_entry("sunshine", entry, day, year) / float(mr["days"]),
		"humidity": e["rh"],
		"seed_key": seed_key,
	}


## 整月确定性生成（带缓存）。结构上即未来评分筛选的“月度预生成”层。
func month_report(year: int, month: int, entry_id := "") -> Dictionary:
	var key := "%04d-%02d" % [year, month]
	if _cal_valid():
		# 键必须区分月序（entry_id 为空时按 mi 寻月）与插入月寻址
		key = "%d|%d" % [year, month] if entry_id.is_empty() else "%d|%s" % [year, entry_id]
	if _month_cache.has(key):
		return _month_cache[key]
	var rep := _generate_month(year, month, _resolve_entry(year, month, entry_id))
	_month_cache[key] = rep
	return rep


func _generate_month(year: int, month: int, entry: Dictionary) -> Dictionary:
	var days := int(entry.days)
	var seeds := _day_seeds(year, entry, 1)
	var rng_year := WorldRng.rng_from_seed(seeds.year_seed)
	var rng_month := WorldRng.rng_from_seed(seeds.month_seed)

	# —— 年平面（气候现象实现案 T1，批复 §五-6/§二-11）：年度种子向量化——12 个月的
	# 温度异常各自独立 randfn（随机带符号、不强制零和，多年渐近趋零），幅度乘城市
	# 气候稳定度；降水比保持年尺度单值（旱年/涝年）。
	var stability := clampf(float(city.get("climate_stability", 1.0)), 0.2, 2.0)
	var year_temps := PackedFloat64Array()
	for k in 12:
		year_temps.append(rng_year.randfn(0.0, YEAR_TEMP_SIGMA) * stability)
	var year_precip := clampf(1.0 + rng_year.randfn(0.0, YEAR_PRECIP_SIGMA)
			+ _city_precip_bias(), 0.6, 1.5)
	var month_temp_a := rng_month.randfn(0.0, MONTH_TEMP_SIGMA)
	var city_offset := _city_temp_offset()

	# —— 世界参数 ——
	var sigma := clampf(_worldf("month_temp_sigma", 2.2), 0.2, 20.0)
	var smoothing := clampf(_worldf("month_smoothing", 0.5), 0.0, 1.0)
	var reconcile := clampf(_worldf("monthly_total_strength", 0.0), 0.0, 1.0)

	# —— 1. 雨日布局（raint 锁定；月度种子洗牌；M2 起由门限机制接替）——
	var col := _col(entry)
	var rain_target := clampi(roundi(_col_value_or("rain_days", col, 0.0)), 0, days)
	var order := range(days)
	for i in range(days - 1, 0, -1):
		var j := rng_month.randi_range(0, i)
		var tmp: int = order[i]
		order[i] = order[j]
		order[j] = tmp
	var rain_set := {}
	for i in rain_target:
		rain_set[order[i] + 1] = true

	# —— 月尺度气候目标（col 先于此处确定——年平面按气候列取当年该月异常）——
	var year_temp_a: float = year_temps[clampi(col - 1, 0, 11)]
	var rmean_total := maxf(_col_value_or("precip", col, 0.0) * year_precip, 0.0)
	var snow_ratio := clampf(
		_col_value_or("snow_days", col, 0.0) / maxf(_col_value_or("rain_days", col, 1.0), 1.0),
		0.0, 1.0)
	var td_month := _dewpoint_from(
		_col_value_or("mean_temp", col,
				(_col_value_or("high_temp", col, 15.0) + _col_value_or("low_temp", col, 5.0)) * 0.5),
		_col_value_or("humidity", col, 70.0))
	var base_offset := year_temp_a + month_temp_a + city_offset

	# —— 2/3. 逐日原始项（第一遍：只掷种子，不组装）——
	var raw_mm := {}
	var raw_a := {}
	var sky_roll := {}
	var snow_roll := {}
	var mod_roll := {}
	var wind_roll := {}
	var wind_base := _wind_base()
	for d in range(1, days + 1):
		var rng_d := WorldRng.rng_from_seed(_day_seeds(year, entry, d).day_seed)
		raw_mm[d] = rng_d.randf_range(0.2, 8.0) if rain_set.has(d) else 0.0
		raw_a[d] = rng_d.randfn(0.0, sigma)
		sky_roll[d] = rng_d.randf()
		snow_roll[d] = rng_d.randf()
		mod_roll[d] = [rng_d.randf(), rng_d.randf()]
		wind_roll[d] = rng_d.randf()

	# —— 平滑 + 零和收敛（凑齐月积温）：先平滑，再对最终距平做零和——
	# 月均值由 base_offset（年度+月度+城市偏置）承担，strength=1 时恰好凑齐
	var final_a := {}
	var mean_a := 0.0
	for d in range(1, days + 1):
		var dn := _day_number(year, entry, d)
		var a: float = lerpf(raw_a[d], WorldRng.smooth_day_noise(world_id, dn) * sigma * 1.2, smoothing)
		final_a[d] = a
		mean_a += a
	mean_a /= days
	var anomaly_shift := -mean_a * reconcile
	for d in range(1, days + 1):
		final_a[d] += anomaly_shift

	# —— 降水量对账：独立量 → rmean 总量分配，按 reconcile 插值 ——
	if rain_target > 0 and reconcile > 0.0:
		var wsum := 0.0
		var weights := {}
		for d in rain_set:
			var w: float = raw_mm[d] + 0.4
			weights[d] = w
			wsum += w
		for d in rain_set:
			var reconciled: float = weights[d] / wsum * rmean_total
			raw_mm[d] = lerpf(raw_mm[d], reconciled, reconcile)

	# —— 4/5. 逐日组装 ——
	var day_entries := []
	for d in range(1, days + 1):
		var anomaly: float = final_a[d]
		var high := _blend_entry("high_temp", entry, d, year) + base_offset + anomaly
		var low := _blend_entry("low_temp", entry, d, year) + base_offset + anomaly
		var is_rain: bool = rain_set.has(d)
		var sky := SkyKind.RAINY
		var snow := false
		var precip: float = raw_mm[d]
		if not is_rain:
			# 晴概率 = 日照标定 − 云量面偏置（云面高处更难晴）
			var p_sunny := clampf((_blend_entry("sunshine", entry, d, year) / float(days)
					- SUNNY_BASE) / SUNNY_DIV - _cloud_bias(), SUNNY_MIN, SUNNY_MAX)
			sky = SkyKind.SUNNY if sky_roll[d] < p_sunny else SkyKind.CLOUDY
		else:
			# 冷期雨日按 snow_days/raint 比例转雪
			if low < SNOW_TEMP_MAX and snow_roll[d] < snow_ratio:
				snow = true
		match sky:
			SkyKind.RAINY:
				high -= 1.8 + mod_roll[d][0] * 1.6
				low += 0.6 + mod_roll[d][1] * 0.6
			SkyKind.CLOUDY:
				high -= 0.8 + mod_roll[d][0] * 0.8
				low += 0.3
			SkyKind.SUNNY:
				high += 0.6
				low -= 0.3
		# 气象记录硬钳制（硬否决层，缺数据跳过）
		var rec_high := _blend_entry("record_high", entry, d, year)
		var rec_low := _blend_entry("record_low", entry, d, year)
		if not is_nan(rec_high):
			high = minf(high, rec_high)
		if not is_nan(rec_low):
			low = maxf(low, rec_low)
		low = minf(low, high - 1.0)
		# 露点中介：月露点 + 当日温标 → 日湿度
		var rh := _rh_from((high + low) * 0.5, td_month)
		if is_rain:
			rh = maxf(rh, 92.0)
		var wind := clampf(wind_base + wind_roll[d] * 3.0, 0.2, 20.0)
		day_entries.append({
			"day": d, "sky": sky, "snow": snow, "precip_mm": precip,
			"high": high, "low": low, "rh": rh, "wind": wind, "anomaly": anomaly,
		})

	return {
		"days": days,
		"rain_target": rain_target,
		"rain_prob": float(rain_target) / float(days) if days > 0 else 0.0,
		"precip_total": rmean_total,
		"year_temp_a": year_temp_a,
		"month_temp_a": month_temp_a,
		"city_offset": city_offset,
		"day_entries": day_entries,
	}


# —— 露点中介（Magnus 公式，a=17.62 b=243.12）——

## 温度（℃）+ 相对湿度（%）→ 露点（℃）
static func _dewpoint_from(t_c: float, rh_pct: float) -> float:
	var rh := clampf(rh_pct, 1.0, 100.0)
	var g := log(rh / 100.0) + 17.62 * t_c / (243.12 + t_c)
	return 243.12 * g / (17.62 - g)


## 温度（℃）+ 露点（℃）→ 相对湿度（%）
static func _rh_from(t_c: float, td_c: float) -> float:
	var g_t := 17.62 * t_c / (243.12 + t_c)
	var g_td := 17.62 * td_c / (243.12 + td_c)
	return clampf(100.0 * exp(g_td - g_t), 1.0, 100.0)


## 按公历推进一天，返回 {"year","month","day"}。
static func next_date(year: int, month: int, day: int) -> Dictionary:
	var d := day + 1
	var m := month
	var y := year
	if d > _days_in_month(y, m):
		d = 1
		m += 1
		if m > 12:
			m = 1
			y += 1
	return {"year": y, "month": m, "day": d}


static func _days_in_month(year: int, month: int) -> int:
	const LENGTHS := [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
	var d: int = LENGTHS[month - 1]
	if month == 2 and _is_leap_year(year):
		d = 29
	return d


static func _is_leap_year(year: int) -> bool:
	return (year % 4 == 0 and year % 100 != 0) or year % 400 == 0


static func _prev_month(month: int) -> int:
	return 12 if month == 1 else month - 1


static func _next_month(month: int) -> int:
	return 1 if month == 12 else month + 1


## 气候值插值（公历轨道入口，保留旧签名）：月中央取本月纯值，靠月初/月末与相邻月份按窗口加权。
func _blend(key: String, month: int, day: int, year: int) -> float:
	return _blend_entry(key, {"id": str(month), "mi": month, "insert": false,
			"days": _days_in_month(year, month)}, day, year)


## 理想日曲线（气候现象实现案 T2，批复 §五-8「任何情况都不能在固定的某日做气温突变」）：
## 距月中心越远越向邻月靠拢——月中 w=1、月界 w=0.5，smoothstep C1 连续且月界两侧对称
## （上月末 = 0.5·A+0.5·B = 次月初）→ 全年逐日曲线无任何一天的阶跃。
## 月平滑强度（world month_blend 0..1）缩放过渡深度：1=彻底平滑（默认），0=旧锐切（兼容逃生）。
## 邻月口径不变：历法轨道取年内相邻**有效**条目的气候列（首尾跨年回卷）；公历兜底取 ±1 月。
func _blend_entry(key: String, entry: Dictionary, day: int, year: int) -> float:
	if climate == null:
		return NAN
	var days: int
	var own_col: int
	var nb_col: int
	if _cal_valid():
		days = int(entry.days)
		own_col = _col(entry)
		var ents := CalendarRules.active_months(part, year)
		var idx := -1
		for k in ents.size():
			if str(ents[k].id) == str(entry.id):
				idx = k
				break
		var prev_col := own_col
		var next_col := own_col
		if idx >= 0 and ents.size() > 1:
			prev_col = CalendarRules.climate_column(part, str(ents[(idx - 1 + ents.size()) % ents.size()].id))
			next_col = CalendarRules.climate_column(part, str(ents[(idx + 1) % ents.size()].id))
		var fs := day - 0.5
		var fe := days - day + 0.5
		nb_col = prev_col if fs <= fe else next_col
	else:
		var month := int(entry.mi)
		days = _days_in_month(year, month)
		own_col = month
		nb_col = _prev_month(month) if (day - 0.5) <= (days - day + 0.5) else _next_month(month)
	var own := climate.month_value(key, own_col)
	var neighbor := climate.month_value(key, nb_col)
	# 距月中心的归一化距离 0（月中）…1（首末两日恰为 1——分母取 (days−1)/2），
	# 边界日权重精确 0.5 → 月界两侧逐位相等且斜率为零（全局 C1，任何一天无阶跃）
	var from_center := absf(float(day) - 0.5 * float(days + 1)) / maxf(1.0, 0.5 * float(days - 1))
	var t := clampf(from_center, 0.0, 1.0)
	var blend := clampf(_worldf("month_blend", 1.0), 0.0, 1.0)
	var w_own := 1.0 - 0.5 * (t * t * (3.0 - 2.0 * t)) * blend
	if is_nan(own):
		return neighbor
	if is_nan(neighbor):
		return own
	return lerpf(neighbor, own, w_own)


func _city_temp_offset() -> float:
	if world_id.is_empty() or city.is_empty():
		return 0.0
	# 图表随机·温度面：城市经纬度读高度 → 站点温度偏置
	return WorldRng.chart_field(world_id, WorldRng.FIELD_TEMPERATURE,
			float(city.get("lati", 0.0)), float(city.get("long", 0.0))) * NOISE_TEMP_SCALE


## 图表随机·降水比面：城市经纬度读高度 → 年降水比偏置（±0.10）
func _city_precip_bias() -> float:
	if world_id.is_empty() or city.is_empty():
		return 0.0
	return WorldRng.chart_field(world_id, WorldRng.FIELD_PRECIPITATION,
			float(city.get("lati", 0.0)), float(city.get("long", 0.0))) * 0.10


## 图表随机·云量面：城市经纬度读高度 → 晴概率偏置（±0.25）
func _cloud_bias() -> float:
	if world_id.is_empty() or city.is_empty():
		return 0.0
	return WorldRng.chart_field(world_id, WorldRng.FIELD_CLOUD,
			float(city.get("lati", 0.0)), float(city.get("long", 0.0))) * 0.25


## 图表随机·风面：城市经纬度读高度 → 基准风速（m/s，2±3 → 钳 0.2..5）
func _wind_base() -> float:
	var base := 2.0
	if not world_id.is_empty() and not city.is_empty():
		base += WorldRng.chart_field(world_id, WorldRng.FIELD_WIND,
				float(city.get("lati", 0.0)), float(city.get("long", 0.0))) * 3.0
	return clampf(base, 0.2, 5.0)


func _worldf(key: String, fallback: float) -> float:
	var v = world.get(key, fallback)
	return fallback if typeof(v) != TYPE_FLOAT and typeof(v) != TYPE_INT else float(v)


func _month_value_or(key: String, month: int, fallback: float) -> float:
	var v := climate.month_value(key, month) if climate != null else NAN
	return fallback if is_nan(v) else v


## 按气候列取值（历法轨道）。
func _col_value_or(key: String, col: int, fallback: float) -> float:
	var v := climate.month_value(key, col) if climate != null else NAN
	return fallback if is_nan(v) else v
