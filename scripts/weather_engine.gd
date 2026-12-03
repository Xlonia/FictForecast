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
var phenomena: Array = []   # 世界现象定义（M2：过境实体；空 = 现状行为）
var factors: Array = []     # 地理因子（M4：修饰/伸缩/点缓冲/点拖拽；接替 0.0.3）
var _inst_cache := {}  # 绝对年首日 -> 实例数组（M2）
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
	phenomena = frame.get("phenomena", []) if typeof(frame.get("phenomena", null)) == TYPE_ARRAY else []
	factors = frame.get("factors", []) if typeof(frame.get("factors", null)) == TYPE_ARRAY else []


func _cal_valid() -> bool:
	return not part.is_empty() and part.has("months")


## 该 entry 的气候列：历法轨道=climate_column（插入月继承 after 月，批复 1）；公历兜底=月序本身。
func _col(entry: Dictionary) -> int:
	return part_col(str(entry.id), int(entry.mi))


## ADSR 包络纯函数（现象实现案 §六-2；AdsrEnvelope 组件同源实现）：
## t=出生后已过天数；分段 A 0→1 / D 1→S / 延音 S / R S→0（分段线性，v1）。
static func adsr_value(t: float, life_days: float, a: float, d: float,
		s_lvl: float, s_days: float, r: float) -> float:
	var sus_start := maxf(0.1, a)
	var dec_end := sus_start + maxf(0.1, d)
	var rel_start := maxf(dec_end + maxf(0.1, s_days), life_days - maxf(0.1, r))
	if t <= 0.0:
		return 0.0
	if t < sus_start:
		return clampf(t / sus_start, 0.0, 1.0)
	if t < dec_end:
		return lerpf(1.0, clampf(s_lvl, 0.0, 1.0), clampf((t - sus_start) / maxf(0.01, d), 0.0, 1.0))
	if t < rel_start:
		return clampf(s_lvl, 0.0, 1.0)
	if t < maxf(life_days, rel_start + 0.01):
		return lerpf(clampf(s_lvl, 0.0, 1.0), 0.0,
				clampf((t - rel_start) / maxf(0.01, r), 0.0, 1.0))
	return 0.0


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


# ———————— 现象实体（M2；过境触发替代月频率向量——批复 §六-1）————————

## 当年绝对年首日（分区历法口径的种子绝对日）。
func _year_abs_start(year: int) -> int:
	return _abs_unix_day(year, _first_entry(year), 1)


## 该年该现象的实例数组（缓存键=绝对年首日+现象下标）。
func _instances_for(year: int, phen: Dictionary, pidx: int) -> Array:
	var y_abs := _year_abs_start(year)
	var key := "%d|%d" % [y_abs, pidx]
	if _inst_cache.has(key):
		return _inst_cache[key]
	var out: Array = []
	var origin: Dictionary = phen.get("origin", {})
	var p := clampf(float(origin.get("p_per_day", 0.0)), 0.0, 1.0)
	var season: Array = origin.get("season", [1, 12])
	var sa := int(season[0]) if season.size() > 0 else 1
	var sb := int(season[1]) if season.size() > 1 else 12
	var rng := WorldRng.rng_from_seed(hash("%s|%d|%s" % [world_id, y_abs, str(phen.get("id", pidx))]))
	var dur: Array = phen.get("duration_hours", [48.0, 96.0])
	var dmin := float(dur[0]) if dur.size() > 0 else 48.0
	var dmax := float(dur[1]) if dur.size() > 1 else 96.0
	# 路线 v2（批复：纯空间贝塞尔+固定速度+多路径加权标号；关键帧 t 弃用按弧长参数化）
	var routes: Array = []
	for r in phen.get("routes", []):
		if typeof(r) == TYPE_DICTIONARY:
			routes.append({"pts": _parse_path_pts(str(r.get("d", "")))["pts"],
					"weight": maxf(0.0, float(r.get("weight", 1.0)))})
	if routes.is_empty():
		var kf_src: Array = phen.get("path_keyframes", [])
		if kf_src.size() >= 2:
			var pts0 := PackedVector2Array()
			for kff in kf_src:
				pts0.append(Vector2(float(kff.get("x", 0.0)), float(kff.get("y", 0.0))))
			routes.append({"pts": pts0, "weight": 1.0})
	var guard := 0
	for d in range(1, 400):
		guard += 1
		if guard > 400:
			break
		var m := ((d - 1) % 12) + 1  # 近似月序（季窗口径）
		if m < mini(sa, sb) or m > maxi(sa, sb):
			continue
		if d > _days_in_year_total():
			break
		if rng.randf() >= p:
			continue
		# 出生：日序 d（年内近似序）→ 绝对日；参数区间抽样
		var birth := y_abs + d - 1
		var life_days := maxf(0.5, rng.randf_range(dmin, dmax) / 24.0)
		var lat := rng.randf_range(
				float(origin.get("lat_min", -30.0)), float(origin.get("lat_max", 30.0)))
		var route := _pick_route(routes, rng)
		var spawn_pos := _route_pos(route, 0.0)
		var lat0: float = spawn_pos.lat
		var lon0: float = spawn_pos.long
		if (route.get("pts", PackedVector2Array()) as PackedVector2Array).is_empty():
			lat0 = lat  # 无路线：出生纬度区间
			lon0 = _spawn_long(rng)
		var inst := {
			"phen": phen, "birth": birth, "life": life_days, "route": route,
			"travel": 0.0,
			"lat0": lat0, "lon0": lon0,
			"seed": hash("%s|%d|%s" % [world_id, birth, str(phen.get("id", pidx))]),
		}
		out.append(inst)
		if out.size() >= 60:
			break
	_inst_cache[key] = out
	return out


func _days_in_year_total() -> int:
	return 366


## 出生经度：世界地图经度窗（无图则全局）。
func _spawn_long(rng: RandomNumberGenerator) -> float:
	var mp: Dictionary = world.get("map", {}) if not world.is_empty() else {}
	if mp.has("lon_span") and float(mp.get("lon_span", 0.0)) > 0.0:
		var center := float(mp.get("center_long", 0.0))
		var span := float(mp["lon_span"])
		return rng.randf_range(center - span * 0.5, center + span * 0.5)
	return rng.randf_range(-180.0, 180.0)


## 关键帧插值（t=生命分数 0..1；x/y 归一化 → 世界经纬窗）。无关键帧 = 静止于出生点。
## 加权抽路线（批复：多条路径线加权标号）。
func _pick_route(routes: Array, rng: RandomNumberGenerator) -> Dictionary:
	if routes.is_empty():
		return {"pts": PackedVector2Array(), "weight": 1.0}
	var total := 0.0
	for r in routes:
		total += float(r["weight"])
	if total <= 0.0:
		return routes[0]
	var roll := rng.randf() * total
	for r in routes:
		roll -= float(r["weight"])
		if roll <= 0.0:
			return r
	return routes[routes.size() - 1]


## 归一化点(0..1) → 世界经纬（世界地图窗）。
func _norm_to_ll(x: float, y: float) -> Vector2:
	var mp: Dictionary = world.get("map", {}) if not world.is_empty() else {}
	var lat_top := float(mp.get("lat_top", 90.0)) if mp.has("lat_top") else 90.0
	var lat_bot := float(mp.get("lat_bottom", -90.0)) if mp.has("lat_bottom") else -90.0
	var lon_span := float(mp.get("lon_span", 360.0)) if mp.has("lon_span") else 360.0
	var lon_c := float(mp.get("center_long", 0.0)) if mp.has("center_long") else 0.0
	return Vector2(x * lon_span + lon_c - lon_span * 0.5, lat_top - y * (lat_top - lat_bot))


## 路线总弧长（km，经地图窗换算）。
func _route_len_km(route: Dictionary) -> float:
	var pts: PackedVector2Array = route.get("pts", PackedVector2Array())
	var total := 0.0
	for k in range(1, pts.size()):
		var a: Vector2 = _norm_to_ll(pts[k - 1].x, pts[k - 1].y)
		var b: Vector2 = _norm_to_ll(pts[k].x, pts[k].y)
		total += a.distance_to(b) * 111.32
	return total


## 沿线按弧长取点（km）；返回 {lat, long, heading}。
func _route_pos(route: Dictionary, travel_km: float) -> Dictionary:
	var pts: PackedVector2Array = route.get("pts", PackedVector2Array())
	if pts.is_empty():
		return {"lat": 0.0, "long": 0.0, "heading": 0.0}
	var travel := maxf(0.0, travel_km)
	for k in range(1, pts.size()):
		var a: Vector2 = _norm_to_ll(pts[k - 1].x, pts[k - 1].y)
		var b: Vector2 = _norm_to_ll(pts[k].x, pts[k].y)
		var seg := a.distance_to(b) * 111.32
		if travel <= seg:
			var f := travel / maxf(0.01, seg)
			var p := a.lerp(b, f)
			return {"lat": p.y, "long": p.x, "heading": rad_to_deg(a.angle_to_point(b))}
		travel -= seg
	var last := _norm_to_ll(pts[pts.size() - 1].x, pts[pts.size() - 1].y)
	return {"lat": last.y, "long": last.x, "heading": 0.0}


## 实例位置（已行进弧长 + 因子位移）。
func _instance_pos(inst: Dictionary, t: float) -> Dictionary:
	var route: Dictionary = inst.get("route", {"pts": PackedVector2Array(), "weight": 1.0})
	if (route.get("pts", PackedVector2Array()) as PackedVector2Array).is_empty():
		return {"lat": float(inst.get("lat0", 0.0)), "long": float(inst.get("lon0", 0.0)),
				"heading": 0.0}
	var pos := _route_pos(route, float(inst.get("travel", 0.0)))
	if inst.has("pos_off"):
		var off: Vector2 = inst["pos_off"]
		pos.lat += off.y
		pos.long += off.x
	return pos


## 实例第 di 天的位置（因子积分表驱动）。
func _instance_pos_at(inst: Dictionary, di: int) -> Dictionary:
	var route: Dictionary = inst.get("route", {"pts": PackedVector2Array(), "weight": 1.0})
	var daily: Array = inst.get("daily", [])
	var travel := 0.0
	var off := Vector2.ZERO
	if daily.size() > 0:
		var i := clampi(di, 0, daily.size() - 1)
		travel = float(daily[i].travel)
		off = daily[i].off
	var pos := _route_pos(route, travel)
	pos.lat += off.y
	pos.long += off.x
	return pos


## 空路线（静止团块）位置 = 出生点 + 位移（批L 修复：不再落 (0,0)）。
func _instance_pos_static(inst: Dictionary, off: Vector2) -> Dictionary:
	return {"lat": float(inst.get("lat0", 0.0)) + off.y,
			"long": float(inst.get("lon0", 0.0)) + off.x, "heading": 0.0}


## SVG path 子集解析（M/L/C/Z，绝对坐标）→ 折线点列；返回 {pts, closed}。C 三次贝塞尔按 8 段采样。
static func _parse_path_pts(d: String) -> Dictionary:
	var pts := PackedVector2Array()
	var closed := false
	var cur := Vector2.ZERO
	var tokens := d.replace(",", " ").split(" ", false)
	var i := 0
	var cmd := ""
	while i < tokens.size():
		var tk := tokens[i]
		if tk == "M" or tk == "L" or tk == "C" or tk == "Z":
			cmd = tk
			i += 1
			if cmd == "Z":
				closed = true
			continue
		if cmd == "M" or cmd == "L":
			if i + 1 < tokens.size():
				cur = Vector2(tokens[i].to_float(), tokens[i + 1].to_float())
				pts.append(cur)
			i += 2
		elif cmd == "C":
			if i + 5 < tokens.size():
				var p0 := cur
				var p1 := Vector2(tokens[i].to_float(), tokens[i + 1].to_float())
				var p2 := Vector2(tokens[i + 2].to_float(), tokens[i + 3].to_float())
				var p3 := Vector2(tokens[i + 4].to_float(), tokens[i + 5].to_float())
				for s in 8:
					var u := (s + 1) / 8.0
					var q := p0.lerp(p1, u).lerp(p1.lerp(p2, u), u)
					cur = q.lerp(p2.lerp(p3, u), u)
					pts.append(cur)
			i += 6
		else:
			i += 1
	return {"pts": pts, "closed": closed}


static func _pt_in_poly(pt: Vector2, pts: PackedVector2Array) -> bool:
	if pts.size() < 3:
		return false
	var inside := false
	var j := pts.size() - 1
	for k in pts.size():
		var a := pts[k]
		var b := pts[j]
		if (a.y > pt.y) != (b.y > pt.y) and pt.x < (b.x - a.x) * (pt.y - a.y) / (b.y - a.y) + a.x:
			inside = not inside
		j = k
	return inside


static func _dist_to_polyline(pt: Vector2, pts: PackedVector2Array) -> float:
	var best := 1e12
	for k in range(1 if pts.size() > 1 else 0, pts.size()):
		var a := pts[k - 1]
		var b := pts[k]
		var ab := b - a
		var u := 0.0
		if ab.length_squared() > 0.0001:
			u = clampf((pt - a).dot(ab) / ab.length_squared(), 0.0, 1.0)
		best = minf(best, pt.distance_to(a + ab * u))
	return best


## 因子随机（批复：正态/线性、逐实例）。
static func _factor_rand(rng: RandomNumberGenerator, mode: String, strength: float) -> float:
	if mode == "linear":
		return rng.randf_range(1.0 - strength, 1.0 + strength)
	return clampf(rng.randfn(1.0, maxf(0.01, strength)), 0.1, 3.0)


## 因子结算（M4）：实例逐日积分——点缓冲改时间流速（拦截=冻结+就地收尾）、点拖拽加位移矢量、
## 伸缩改覆盖半轴；修饰在日场中直接加维。全部逐实例随机（种子=实例×因子），确定性保持。
func _apply_factors(year: int, insts: Array) -> void:
	if factors.is_empty() or insts.is_empty():
		return
	var y_abs := _year_abs_start(year)
	var parsed := {}
	for f in factors:
		var fid := str(f.get("id", ""))
		if not parsed.has(fid):
			var sh: Dictionary = f.get("shape", {})
			parsed[fid] = _parse_path_pts(str(sh.get("path", "")))
	for inst_v in insts:
		var inst: Dictionary = inst_v
		var rng := RandomNumberGenerator.new()
		rng.seed = hash("%s|%d|%s" % [world_id, int(inst["birth"]), "fac"])
		var life_days := float(inst["life"])
		var spd_km_day := clampf(float(inst["phen"].get("speed_kmh", 10.0)), 0.0, 3000.0) * 24.0
		var route_len := _route_len_km(inst.get("route", {"pts": PackedVector2Array(), "weight": 1.0}))
		var travel := 0.0
		var off := Vector2.ZERO
		var scale_mul := 1.0
		var dead_day := -1
		var daily: Array = []
		var day := 0
		while day < int(ceil(life_days)) + 1 and dead_day < 0:
			var speed_mul := 1.0
			var drag_add := Vector2.ZERO
			for f in factors:
				var fid := str(f.get("id", ""))
				var kind := str(f.get("kind", ""))
				var targets: Dictionary = f.get("targets", {})
				var ids: Array = targets.get("ids", [])
				var groups: Array = targets.get("groups", [])
				var pid := str(inst["phen"].get("id", ""))
				if (ids.has(pid) or groups.has(str(inst["phen"].get("group", "")))) == false:
					continue
				var power: Dictionary = f.get("power", {})
				var rand_cfg: Dictionary = f.get("rand", {})
				var fr := _factor_rand(rng, str(rand_cfg.get("mode", "normal")),
						float(rand_cfg.get("strength", 0.3)))
				var sh: Dictionary = parsed.get(fid, {"pts": PackedVector2Array(), "closed": false})
				var pts: PackedVector2Array = sh["pts"]
				if pts.is_empty():
					continue
				# 因子形状=世界坐标（度）；实例当日中心 = 路线行进 + 已积位移
				var pos := _instance_pos_at(inst, day)
				if (inst.get("route", {"pts": PackedVector2Array()})["pts"] as PackedVector2Array).is_empty():
					pos = _instance_pos_static(inst, off)
				var center := Vector2(float(pos.long), float(pos.lat))
				var stroke := float(f.get("shape", {}).get("stroke_deg", 1.0))
				var inside := _pt_in_poly(center, pts) if sh["closed"] \
						else _dist_to_polyline(center, pts) <= maxf(0.01, stroke)
				var latched_key := "latch_" + fid
				var crossed := false
				if not sh["closed"] and not bool(inst.get(latched_key, false)):
					# 开放形状：日行进线段与折线相交即触发（前后两采样点连线）
					var pos2 := _instance_pos_at(inst, day + 1)
					var seg_a := center
					var seg_b := Vector2(float(pos2.long), float(pos2.lat))
					for k in range(1, pts.size()):
						var a := pts[k - 1]
						var b := pts[k]
						var ab := b - a
						var sb := seg_b - seg_a
						var denom := ab.x * sb.y - ab.y * sb.x
						if absf(denom) > 0.000001:
							var u := ((a - seg_a).x * sb.y - (a - seg_a).y * sb.x) / denom
							var v := ((seg_a - a).x * ab.y - (seg_a - a).y * ab.x) / -denom
							if u >= 0.0 and u <= 1.0 and v >= 0.0 and v <= 1.0:
								crossed = true
								break
				match kind:
					"buffer":
						if sh["closed"] and inside:
							speed_mul *= float(power.get("speed_mul", 1.0)) * fr
							if bool(power.get("intercept", false)) and speed_mul <= 0.02:
								dead_day = day + 1
						elif not sh["closed"] and (inside or crossed):
							inst[latched_key] = true
							speed_mul *= float(power.get("speed_mul", 1.0)) * fr
							if bool(power.get("intercept", false)) and speed_mul <= 0.02:
								dead_day = day + 1
					"drag":
						var dh := float(power.get("drag_heading", 90.0))
						var ds := float(power.get("drag_speed", 0.0)) * fr
						var dv := Vector2(cos(deg_to_rad(dh)) * ds, sin(deg_to_rad(dh)) * ds)
						if sh["closed"] and inside:
							drag_add += dv
						elif not sh["closed"] and (inside or crossed) and not bool(inst.get(latched_key, false)):
							inst[latched_key] = true
							inst["drag_vec"] = dv
							inst["drag_until"] = day + int(power.get("drag_days", 3.0))
					"scale":
						if (sh["closed"] and inside) or (not sh["closed"] and (inside or crossed)):
							if not bool(inst.get(latched_key + "_sc", false)):
								inst[latched_key + "_sc"] = true
								inst["scale_mul"] = float(power.get("scale_mul", 1.0)) * fr
					"modify":
						pass  # 修饰在日场（_phen_day_field）中对城市生效，不走实例
					_:
						pass
			# 拖拽闩锁期：叠加位移矢量
			if inst.has("drag_vec") and day <= int(inst.get("drag_until", -1)):
				drag_add += inst["drag_vec"]
			off += drag_add
			travel = minf(travel + spd_km_day * speed_mul, route_len)
			daily.append({"travel": travel, "off": off, "scale": scale_mul})
			day += 1
			if dead_day > 0 and day >= dead_day:
				break
		inst["daily"] = daily
		inst["scale_mul"] = scale_mul
		if dead_day > 0:
			inst["life"] = minf(life_days, float(dead_day) + 0.5)  # 拦截：就地快速衰减


## 修饰因子的城市-日维度加成（M4）：静态形状覆盖城市即生效（世界坐标，不随实例运动）。
func _phen_modify_field(year: int, col: int, days: int) -> Dictionary:
	var out := {"th": PackedFloat64Array(), "tl": PackedFloat64Array(), "cloud": PackedFloat64Array()}
	for d in days:
		out["th"].append(0.0)
		out["tl"].append(0.0)
		out["cloud"].append(0.0)
	if factors.is_empty() or climate == null:
		return out
	var c_lat := float(city.get("lati", 0.0))
	var c_long := float(city.get("long", 0.0))
	var center := Vector2(c_long, c_lat)
	for f in factors:
		if str(f.get("kind", "")) != "modify":
			continue
		var power: Dictionary = f.get("power", {})
		var rand_cfg: Dictionary = f.get("rand", {})
		var sh: Dictionary = _parse_path_pts(str(f.get("shape", {}).get("path", "")))
		if (sh["pts"] as PackedVector2Array).is_empty():
			continue
		var covered: bool = _pt_in_poly(center, sh["pts"]) if sh["closed"] \
				else _dist_to_polyline(center, sh["pts"]) <= maxf(0.01, float(f.get("shape", {}).get("stroke_deg", 1.0)))
		if not covered:
			continue
		var rng := RandomNumberGenerator.new()
		rng.seed = hash("%s|%d|%s|modify" % [world_id, col, str(f.get("id", ""))])
		var fr := _factor_rand(rng, str(rand_cfg.get("mode", "normal")), float(rand_cfg.get("strength", 0.3)))
		for d in days:
			out["th"][d] += float(power.get("thigh", 0.0)) * fr
			out["tl"][d] += float(power.get("tlow", 0.0)) * fr
			out["cloud"][d] += float(power.get("cloud", 0.0)) * fr
	return out


## 城市-日包络权重（M2）：Σ(过境实例)——ADSR × 高斯模糊（城市 phen_smoothing）
## × 椭圆覆盖 × 城市倍乘。返回该日各维的合成权重包。
func _phen_day_field(year: int, col: int, days: int, phen_ids: PackedStringArray) -> Dictionary:
	var out := {
		"gate": PackedFloat64Array(), "th": PackedFloat64Array(),
		"tl": PackedFloat64Array(), "cloud": PackedFloat64Array(),
	}
	for d in days:
		out["gate"].append(1.0)
		out["th"].append(0.0)
		out["tl"].append(0.0)
		out["cloud"].append(0.0)
	if phenomena.is_empty() or climate == null:
		return out
	var y_abs := _year_abs_start(year)
	var sigma := maxf(0.0, float(city.get("phen_smoothing", 0.0)))
	var c_lat := float(city.get("lati", 0.0))
	var c_long := float(city.get("long", 0.0))
	var insts: Array = []
	for pi in phenomena.size():
		insts.append_array(_instances_for(year, phenomena[pi], pi))
	_apply_factors(year, insts)
	var mod_field: Dictionary = _phen_modify_field(year, col, days)
	for inst_v in insts:
		var inst: Dictionary = inst_v
		var phen: Dictionary = inst["phen"]
		var pid := str(phen.get("id", ""))
		var rules: Dictionary = phen.get("rules", {})
		var shape: Dictionary = phen.get("shape", {})
		var axes: Array = shape.get("axes_km", [1000.0, 400.0])
		var ax := maxf(1.0, float(axes[0]) if axes.size() > 0 else 1000.0) * 0.5
		var by := maxf(1.0, float(axes[1]) if axes.size() > 1 else 400.0) * 0.5
		var sens := climate.phen_sensitivity(pid, col)
		if sens <= 0.0:
			continue
		var life: Dictionary = phen.get("life", {})
		var a := float(life.get("attack", 0.5))
		var dcy := float(life.get("decay", 1.0))
		var s_lvl := clampf(float(life.get("sustain_level", 0.6)), 0.0, 1.0)
		var s_days := float(life.get("sustain_days", 3.0))
		var r := float(life.get("release", 2.0))
		var life_days := float(inst["life"])
		# 城市逐日权重（含高斯模糊：对包络做 σ=phen_smoothing 的核平均）
		for d in days:
			var abs_d := y_abs + d - 1
			var t := float(abs_d) - float(inst["birth"])
			var w_raw := 0.0
			var w_sum := 0.0
			var g_sum := 0.0
			var ker := int(ceil(sigma * 2.0)) + 1
			for k in range(-ker, ker + 1):
				var tt := t - float(k)
				if tt < 0.0 or tt > life_days:
					continue
				var ev := adsr_value(tt, life_days, a, dcy, s_lvl, s_days, r)
				var gk := 1.0
				if sigma > 0.01:
					gk = exp(-0.5 * float(k * k) / (sigma * sigma))
				w_raw += ev * gk
				w_sum += gk
			if w_sum > 0.0:
				w_raw /= w_sum
			if w_raw <= 0.003:
				continue
			# 覆盖判定：实例当日位置（路线行进积分）与城市的椭圆距离（km）
			var off := Vector2.ZERO
			var scl := 1.0
			var travel_d := 0.0
			var daily: Array = inst.get("daily", [])
			if daily.size() > 0:
				var di := clampi(int(t) - 1, 0, daily.size() - 1)
				travel_d = float(daily[di].travel)
				off = daily[di].off
				scl = float(daily[di].scale)
			var pos: Dictionary
			if (inst.get("route", {"pts": PackedVector2Array()})["pts"] as PackedVector2Array).is_empty():
				pos = _instance_pos_static(inst, off)
			else:
				pos = _instance_pos_at(inst, int(t) - 1)
			var pos_lat := float(pos.lat)
			var pos_long := float(pos.long)
			var dlat := c_lat - pos_lat
			var dlong := wrapf(c_long - pos_long, -180.0, 180.0)
			var dx := dlong * 111.32 * cos(deg_to_rad(0.5 * (c_lat + pos_lat)))
			var dy := dlat * 110.57
			var ax2 := ax * scl
			var by2 := by * scl
			var inside := (dx * dx) / (ax2 * ax2) + (dy * dy) / (by2 * by2) <= 1.0
			if not inside:
				continue
			var w := w_raw * sens
			var gi := d - 1
			out["gate"][gi] *= clampf(1.0 + float(rules.get("rain_bias", 0.0)) * w, 0.05, 8.0)
			out["th"][gi] += float(rules.get("temp_high", 0.0)) * w
			out["tl"][gi] += float(rules.get("temp_low", 0.0)) * w
			out["cloud"][gi] += float(rules.get("cloud", 0.0)) * w
	for d in days:
		out["th"][d - 1] += float(mod_field["th"][d - 1])
		out["tl"][d - 1] += float(mod_field["tl"][d - 1])
		out["cloud"][d - 1] += float(mod_field["cloud"][d - 1])
	return out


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

	# —— 1. 雨日布局（M2 门限机制，批复 §六-3：潜在量+门限两段式，替代锁定+洗牌）——
	var col := _col(entry)
	var phen_field: Dictionary = _phen_day_field(year, col, days, climate.phen_ids())
	var raint_v := _col_value_or("rain_days", col, NAN)
	var rain_set := {}
	var tau_mean := 0.0
	var has_gate := not is_nan(raint_v) and raint_v > 0.0
	if has_gate:
		var tau0 := clampf(raint_v / float(days), 0.01, 0.9)
		var acc := 0.0
		for d in days:
			var td := clampf(tau0 * float(phen_field["gate"][d - 1]), 0.01, 0.95)
			phen_field["gate"][d - 1] = td
			acc += td
		tau_mean = acc / float(days)
	var rain_target := 0
	if not has_gate:
		# 兼容：无 raint 列 → 沿用旧锁路（当 0 雨日处理）
		rain_target = 0
	var order := range(days)
	if not has_gate:
		for i in range(days - 1, 0, -1):
			var j := rng_month.randi_range(0, i)
			var tmp: int = order[i]
			order[i] = order[j]
			order[j] = tmp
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

	# —— T6 渐近补偿（批复 §二-11：随机带符号、多年趋零，不强制逐月归零）——
	# 命中日的包络偏差求均值 μ；非命中日的补偿场按 randfn(μ_shift, 扩散) 抽样
	# （中心 = −comp·μ/n_bg，符号随机由抽样自带）——单年有残差（旱年涝年），多年期望归零。
	# comp = 世界 annual_compensation（占位参数转正为反馈强度）。
	var comp := clampf(_worldf("annual_compensation", 0.0), 0.0, 1.0)
	if comp > 0.0:
		var rng_c := WorldRng.rng_from_seed(hash("%s|%d|comp" % [world_id, year]))
		for dim in ["th", "tl"]:
			var hit_sum := 0.0
			var bg_n := 0
			for d in days:
				if absf(float(phen_field[dim][d - 1])) > 0.01:
					hit_sum += float(phen_field[dim][d - 1])
				else:
					bg_n += 1
			if hit_sum != 0.0 and bg_n > 0:
				var shift := -comp * hit_sum / float(bg_n)
				for d in days:
					if absf(float(phen_field[dim][d - 1])) <= 0.01:
						phen_field[dim][d - 1] += rng_c.randfn(shift, maxf(0.05, absf(shift) * 0.5))

	# —— 2/3. 逐日原始项（第一遍：只掷种子，不组装）——
	var raw_mm := {}
	var raw_a := {}
	var sky_roll := {}
	var snow_roll := {}
	var mod_roll := {}
	var wind_roll := {}
	var wind_base := _wind_base()
	var latent_bar := 0.0
	if has_gate:
		latent_bar = rmean_total / maxf(0.01, tau_mean * float(days))  # 账本自平衡（§六-3 恒等式）
	for d in range(1, days + 1):
		var rng_d := WorldRng.rng_from_seed(_day_seeds(year, entry, d).day_seed)
		if has_gate:
			var tau_d: float = phen_field["gate"][d - 1]
			var latent: float = maxf(0.0, latent_bar * (1.0 + 0.5
					* WorldRng.smooth_day_noise(world_id, _day_number(year, entry, d))))
			if rng_d.randf() < tau_d:
				rain_set[d] = true
				raw_mm[d] = latent
			else:
				raw_mm[d] = 0.0
		else:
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
	# （门限机制下跳过：恒等式已保证总量，对账会破坏 L 分布）
	if rain_target > 0 and reconcile > 0.0 and not has_gate:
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
		var high := _blend_entry("high_temp", entry, d, year) + base_offset + anomaly \
				+ float(phen_field["th"][d - 1])
		var low := _blend_entry("low_temp", entry, d, year) + base_offset + anomaly \
				+ float(phen_field["tl"][d - 1])
		var is_rain: bool = rain_set.has(d)
		var sky := SkyKind.RAINY
		var snow := false
		var precip: float = raw_mm[d]
		if not is_rain:
			# 晴概率 = 日照标定 − 云量面偏置（云面高处更难晴）
			var p_sunny := clampf((_blend_entry("sunshine", entry, d, year) / float(days)
					- SUNNY_BASE) / SUNNY_DIV - _cloud_bias()
					- float(phen_field["cloud"][d - 1]), SUNNY_MIN, SUNNY_MAX)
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

	var rain_count := 0
	for d in rain_set:
		rain_count += 1
	return {
		"days": days,
		"rain_target": rain_count,
		"rain_prob": float(rain_count) / float(days) if days > 0 else 0.0,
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
