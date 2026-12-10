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
var factors: Array = []
var svg_assets: Dictionary = {}   # SVG 资产库（批Q：id → {id,d,space}；因子/路线/形状按 id 分配）     # 地理因子（M4：修饰/伸缩/点缓冲/点拖拽；接替 0.0.3）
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
	svg_assets = frame.get("svg_assets", {}) if typeof(frame.get("svg_assets", null)) == TYPE_DICTIONARY else {}


func _cal_valid() -> bool:
	return not part.is_empty() and part.has("months")


## 该 entry 的气候列：历法轨道=climate_column（插入月继承 after 月，批复 1）；公历兜底=月序本身。
func _col(entry: Dictionary) -> int:
	return part_col(str(entry.id), int(entry.mi))


## ADSR 命中相位纯函数（批Q 批复：Sustain **不放不结束**）——命中后 A 攻击到最大、
## D 衰减到延音电平，然后**无限保持**（不再锚定寿命）；释放 R 从「覆盖终止」
## （现象离开该城）起算，由日场的相位函数在离开后的释放尾里套用。分段线性。
## t_h = 该城被命中后已过的小时数；AdsrEnvelope 组件委托本函数。
static func adsr_hold(t_h: float, a_h: float, d_h: float, s_lvl: float) -> float:
	var a := maxf(0.0, a_h)
	var dec_end := a + maxf(0.0, d_h)
	if t_h <= 0.0:
		return 0.0
	if t_h < a:
		return clampf(t_h / maxf(0.01, a), 0.0, 1.0)
	if t_h < dec_end:
		return lerpf(1.0, clampf(s_lvl, 0.0, 1.0), clampf((t_h - a) / maxf(0.01, d_h), 0.0, 1.0))
	return clampf(s_lvl, 0.0, 1.0)


## life 字段整备（批M：A/D/R 整数小时、S 整数 0..256；旧「天+小数」字段自动迁移）。
## 延音时长不再是字段——延音 = 寿命余量（sustain_days 弃用删除）。
static func life_norm(life: Dictionary) -> Dictionary:
	var out: Dictionary = life.duplicate()
	if out.has("sustain_level") or out.has("sustain_days"):
		out["attack"] = int(round(float(out.get("attack", 0.5)) * 24.0))
		out["decay"] = int(round(float(out.get("decay", 1.0)) * 24.0))
		out["sustain"] = int(round(clampf(float(out.get("sustain_level", 0.6)), 0.0, 1.0) * 256.0))
		out["release"] = int(round(float(out.get("release", 2.0)) * 24.0))
		out.erase("sustain_level")
		out.erase("sustain_days")
	else:
		out["attack"] = int(round(float(out.get("attack", 12))))
		out["decay"] = int(round(float(out.get("decay", 12))))
		out["sustain"] = clampi(int(round(float(out.get("sustain", 154)))), 0, 256)
		out["release"] = int(round(float(out.get("release", 24))))
	return out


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
	var origin: Dictionary = phen.get("origin", {}) \
			if typeof(phen.get("origin")) == TYPE_DICTIONARY else {}
	var p := clampf(float(origin.get("p_per_day", 0.0)), 0.0, 1.0)
	var season: Array = origin.get("season", [1, 12])
	var sa := int(season[0]) if season.size() > 0 else 1
	var sb := int(season[1]) if season.size() > 1 else 12
	var rng := WorldRng.rng_from_seed(hash("%s|%d|%s" % [world_id, y_abs, str(phen.get("id", pidx))]))
	var dur: Array = phen.get("duration_hours", [48.0, 96.0]) \
			if typeof(phen.get("duration_hours")) == TYPE_ARRAY else []
	var dmin := float(dur[0]) if dur.size() > 0 else 48.0
	var dmax := float(dur[1]) if dur.size() > 1 else 96.0
	# 路线 v3（批M 折中关键帧：逐点 dur=到下一点小时数、w=实体随机偏差 km；多路径加权标号；
	# 旧 speed_kmh 只作 ann 缺失时的等速推导基准；旧 path_keyframes 迁移成单条路线）
	var spd0 := clampf(float(phen.get("speed_kmh", 10.0)), 0.0, 3000.0)
	var routes: Array = []
	for r in phen.get("routes", []):
		if typeof(r) == TYPE_DICTIONARY:
			routes.append(_norm_route(_route_entry_geo(r), spd0))
	if routes.is_empty():
		var kf_src: Array = phen.get("path_keyframes", []) \
				if typeof(phen.get("path_keyframes")) == TYPE_ARRAY else []
		if kf_src.size() >= 2:
			var parts := PackedStringArray()
			for kff in kf_src:
				if typeof(kff) != TYPE_DICTIONARY:
					continue
				parts.append("%.4f,%.4f" % [float(kff.get("x", 0.0)), float(kff.get("y", 0.0))])
			routes.append(_norm_route({"d": "M " + " L ".join(parts), "weight": 1.0}, spd0))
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
		var rverts: PackedVector2Array = route.get("verts", PackedVector2Array())
		var start := _route_pos_time(route, 0.0, [])
		var lat0: float = float(start.lat)
		var lon0: float = float(start.long)
		if rverts.is_empty():
			lat0 = lat  # 无路线：出生纬度区间
			lon0 = _spawn_long(rng)
		var inst := {
			"phen": phen, "birth": birth, "life": life_days, "route": route,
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
		return {}  # 批Z 勘误：无路线现象必须得到「真空」路线——非空兜底字典会误触发
		# 「声明了路线但没画=零覆盖」守卫，把驻留现象的覆盖也关掉了（selftest 逮住）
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


## 路线整备（批M 折中关键帧）：顶点 + 分段几何（km 累计）+ 每顶点标注
## {dur: 到下一点的小时数, w: 实体实际路径在该点的随机偏差权重（km）}。
## 旧数据无 ann 时：dur 由 speed_kmh 弧长推导、w=0（等速迁移，批复折中案）。
func _norm_route(entry: Dictionary, fallback_speed_kmh: float) -> Dictionary:
	var parsed: Dictionary = _parse_route_verts(str(entry.get("d", "")))
	var verts: PackedVector2Array = parsed["verts"]
	var seg_geo: Array = []
	for seg_v in parsed["segs"]:
		var pts: PackedVector2Array = seg_v
		var cum := PackedFloat64Array([0.0])
		var total := 0.0
		for k in range(1, pts.size()):
			var a := _norm_to_ll(pts[k - 1].x, pts[k - 1].y)
			var b := _norm_to_ll(pts[k].x, pts[k].y)
			total += a.distance_to(b) * 111.32
			cum.append(total)
		seg_geo.append({"pts": pts, "cum": cum, "len": total})
	var ann_src: Array = entry.get("ann", [])
	var durs := PackedFloat64Array()
	var ws := PackedFloat64Array()
	var spd := maxf(0.5, fallback_speed_kmh)
	for k in verts.size():
		var dur := 0.0
		var w := 0.0
		if k < ann_src.size() and typeof(ann_src[k]) == TYPE_DICTIONARY:
			dur = maxf(0.0, float(ann_src[k].get("dur", 0.0)))
			w = maxf(0.0, float(ann_src[k].get("w", 0.0)))
		elif k < seg_geo.size() and float(seg_geo[k]["len"]) > 0.0:
			dur = float(seg_geo[k]["len"]) / spd
		durs.append(dur)
		ws.append(w)
	var total_h := 0.0
	for k in durs.size() - 1:
		total_h += durs[k]
	return {"verts": verts, "segs": seg_geo, "durs": durs, "ws": ws,
			"weight": maxf(0.0, float(entry.get("weight", 1.0))), "total_h": total_h}


static func _off_at(offs: Array, k: int) -> Vector2:
	if k < 0 or k >= offs.size():
		return Vector2.ZERO
	return offs[k]


## 归一化点 + 偏差（km）→ 经纬度。偏差：南北 110.57 km/度，东西按纬度圈换算。
func _vertex_ll(np: Vector2, off: Vector2) -> Dictionary:
	var ll := _norm_to_ll(np.x, np.y)
	if off != Vector2.ZERO:
		ll.y += off.y / 110.57
		ll.x += off.x / (111.32 * cos(deg_to_rad(clampf(ll.y, -89.0, 89.0))))
	return {"lat": ll.y, "long": ll.x, "heading": 0.0}


## 按「路径时长」取点（批M）：pt_h = 已走过的路径小时数；offs = 逐顶点实体偏差（km），
## 段内线性插值——每个实体的实际路径固定（种子=实例），不逐日抖动。
func _route_pos_time(route: Dictionary, pt_h: float, offs: Array) -> Dictionary:
	var verts: PackedVector2Array = route.get("verts", PackedVector2Array())
	if verts.is_empty():
		return {"lat": 0.0, "long": 0.0, "heading": 0.0}
	var segs: Array = route.get("segs", [])
	var durs: PackedFloat64Array = route.get("durs", PackedFloat64Array())
	var t := maxf(0.0, pt_h)
	if segs.is_empty() or t <= 0.0:
		return _vertex_ll(verts[0], _off_at(offs, 0))
	var acc := 0.0
	for k in segs.size():
		var dur := float(durs[k]) if k < durs.size() else 0.0
		if dur <= 0.0:
			continue  # 零时长段：瞬时通过（终点顶点）
		if t < acc + dur:
			var f := (t - acc) / dur
			var seg: Dictionary = segs[k]
			var target := float(seg["len"]) * f
			var pts: PackedVector2Array = seg["pts"]
			var cum: PackedFloat64Array = seg["cum"]
			var np: Vector2 = pts[pts.size() - 1]
			for j in range(1, pts.size()):
				if target <= float(cum[j]):
					var g := (target - float(cum[j - 1])) / maxf(0.0001, float(cum[j]) - float(cum[j - 1]))
					np = pts[j - 1].lerp(pts[j], g)
					break
			return _vertex_ll(np, _off_at(offs, k).lerp(_off_at(offs, k + 1), f))
		acc += dur
	return _vertex_ll(verts[verts.size() - 1], _off_at(offs, verts.size() - 1))


## 实例状态帧（批O 逐时表）：di=日序（0 基）→ 取当日正午帧（di×24+12 小时）。
func _instance_state_at(inst: Dictionary, di: int) -> Dictionary:
	var hourly: Array = inst.get("hourly", [])
	if hourly.is_empty():
		return {"pt": 0.0, "off": Vector2.ZERO, "scale": 1.0, "walk": []}
	return hourly[clampi(di * 24 + 12, 0, hourly.size() - 1)]


## 实例第 di 天的位置（正午帧：路线行进 + 形状游走 + 因子位移度）。
func _instance_pos_at(inst: Dictionary, di: int) -> Dictionary:
	var route: Dictionary = inst.get("route", {})
	var rverts: PackedVector2Array = route.get("verts", PackedVector2Array())
	var st: Dictionary = _instance_state_at(inst, di)
	if rverts.is_empty():
		var off0: Vector2 = st.off
		return {"lat": float(inst.get("lat0", 0.0)) + off0.y,
				"long": float(inst.get("lon0", 0.0)) + off0.x, "heading": 0.0}
	var pos := _route_pos_time(route, float(st.pt), st.walk)
	var off: Vector2 = st.off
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


## d → 锚模型。anchors[i] = {pos: Vector2, h_out: Vector2, h_in: Vector2}（柄=相对锚点的
## 向量；零向量=角点）。M/L=角点；C 的 c1 归前锚 h_out、c2 归新锚 h_in（SVG 语义）。
## 旧折线数据无损读入（全角点）。
static func _parse_anchors(d: String) -> Dictionary:
	var anchors: Array = []
	var closed := false
	var started := false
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
		if (cmd == "M" or cmd == "L") and i + 1 < tokens.size():
			var p := Vector2(tokens[i].to_float(), tokens[i + 1].to_float())
			anchors.append({"pos": p, "h_out": Vector2.ZERO, "h_in": Vector2.ZERO})
			started = true
			i += 2
		elif cmd == "C" and i + 5 < tokens.size():
			var c1 := Vector2(tokens[i].to_float(), tokens[i + 1].to_float())
			var c2 := Vector2(tokens[i + 2].to_float(), tokens[i + 3].to_float())
			var p3 := Vector2(tokens[i + 4].to_float(), tokens[i + 5].to_float())
			if started and not anchors.is_empty():
				var prev: Dictionary = anchors[anchors.size() - 1]
				prev["h_out"] = c1 - (prev["pos"] as Vector2)
			anchors.append({"pos": p3, "h_out": Vector2.ZERO, "h_in": c2 - p3})
			started = true
			i += 6
		else:
			i += 1
	# 闭合回环去重（批U 勘误）：Z 前端点与首锚重合 → 回环段的 c2 是首锚的入柄，弃重复锚
	if closed and anchors.size() > 1:
		var lasta: Dictionary = anchors[anchors.size() - 1]
		var firsta: Dictionary = anchors[0]
		if (lasta["pos"] as Vector2).is_equal_approx(firsta["pos"] as Vector2):
			firsta["h_in"] = lasta["h_in"]
			anchors.remove_at(anchors.size() - 1)
	return {"anchors": anchors, "closed": closed}


## 锚模型 → d（确定性：同锚两次生成逐字节一致）。任一侧柄非零 → C 段；全零 → L 段。
static func _d_from_anchors(anchors: Array, closed: bool, fmt: String) -> String:
	if anchors.is_empty():
		return ""
	var a0: Dictionary = anchors[0]
	var parts := PackedStringArray()
	parts.append("M %s,%s" % [fmt % (a0["pos"] as Vector2).x, fmt % (a0["pos"] as Vector2).y])
	var n := anchors.size()
	var segs := n - 1  # 相邻锚段（0→1…n-2→n-1）；闭合回环由下方专门块负责，避免双发
	for k in range(1, segs + 1):
		var a: Dictionary = anchors[k]
		var ap: Dictionary = anchors[k - 1]
		var c1: Vector2 = (ap["pos"] as Vector2) + (ap["h_out"] as Vector2)
		var c2: Vector2 = (a["pos"] as Vector2) + (a["h_in"] as Vector2)
		if (ap["h_out"] as Vector2) == Vector2.ZERO and (a["h_in"] as Vector2) == Vector2.ZERO:
			parts.append("L %s,%s" % [fmt % (a["pos"] as Vector2).x, fmt % (a["pos"] as Vector2).y])
		else:
			parts.append("C %s,%s %s,%s %s,%s" % [fmt % c1.x, fmt % c1.y,
					fmt % c2.x, fmt % c2.y, fmt % (a["pos"] as Vector2).x, fmt % (a["pos"] as Vector2).y])
	# 闭合回环（批U 勘误）：直边闭合只写 Z（不写回到原点的重复端点——再解析会多出重复锚）；
	# 曲线闭合写 C 到起点坐标 + Z（行业惯例，如 Illustrator）。Z 前的端点=首锚位置。
	if closed:
		var al: Dictionary = anchors[n - 1]
		var a00: Dictionary = anchors[0]
		var c1w: Vector2 = (al["pos"] as Vector2) + (al["h_out"] as Vector2)
		var c2w: Vector2 = (a00["pos"] as Vector2) + (a00["h_in"] as Vector2)
		if (al["h_out"] as Vector2) != Vector2.ZERO or (a00["h_in"] as Vector2) != Vector2.ZERO:
			parts.append("C %s,%s %s,%s %s,%s" % [fmt % c1w.x, fmt % c1w.y,
					fmt % c2w.x, fmt % c2w.y, fmt % (a00["pos"] as Vector2).x, fmt % (a00["pos"] as Vector2).y])
	return " ".join(parts) + (" Z" if closed else "")


## 路线顶点解析（批M 折中关键帧）：M/L/C 的端点 = 顶点（C 控制点不入顶点列但保形采样）。
## 返回 {verts: PackedVector2Array, segs: Array[PackedVector2Array]}——每段含两端点的采样折线。
static func _parse_route_verts(d: String) -> Dictionary:
	var verts := PackedVector2Array()
	var segs: Array = []  # 每个顶点过渡一段（首点不入段）——segs.size() = verts.size() − 1
	var cur := Vector2.ZERO
	var started := false
	var closed := false  # 批U：闭合回环去重需要知道 Z
	var tokens := d.replace(",", " ").split(" ", false)
	var i := 0
	var cmd := ""
	while i < tokens.size():
		var tk := tokens[i]
		if tk == "M" or tk == "L" or tk == "C" or tk == "Z":
			if tk == "Z":
				closed = true
			cmd = tk
			i += 1
			continue
		if cmd == "M" or cmd == "L":
			if i + 1 < tokens.size():
				cur = Vector2(tokens[i].to_float(), tokens[i + 1].to_float())
				if started:
					verts.append(cur)
					segs.append(PackedVector2Array([verts[verts.size() - 2], cur]))
				else:
					verts.append(cur)  # 首点：只有顶点，没有段
					started = true
			i += 2
		elif cmd == "C":
			if i + 5 < tokens.size():
				var p0 := cur
				var p1 := Vector2(tokens[i].to_float(), tokens[i + 1].to_float())
				var p2 := Vector2(tokens[i + 2].to_float(), tokens[i + 3].to_float())
				var p3 := Vector2(tokens[i + 4].to_float(), tokens[i + 5].to_float())
				verts.append(p3)
				var seg := PackedVector2Array([p0])
				for s in 8:
					var u := (s + 1) / 8.0
					var q := p0.lerp(p1, u).lerp(p1.lerp(p2, u), u)
					cur = q.lerp(p2.lerp(p3, u), u)
					seg.append(cur)
				segs.append(seg)
			i += 6
		else:
			i += 1
	# 闭合回环去重（批U 勘误）：Z 前端点与首顶点重合 → 弃重复顶点与其段
	if closed and verts.size() > 1 and (verts[verts.size() - 1] as Vector2).is_equal_approx(verts[0] as Vector2):
		verts.remove_at(verts.size() - 1)
		if segs.size() >= verts.size() + 1:
			segs.remove_at(segs.size() - 1)
	return {"verts": verts, "segs": segs}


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


## 因子力度（批M 批复：targets = {现象id: 力度} 字典；缺该现象 = 0 = 无影响；
## 引擎乘数 = degree × 逐实例随机）。旧 ids/groups 结构由编辑器迁移成字典。
static func _factor_degree(targets: Dictionary, pid: String) -> float:
	if not targets.has(pid):
		return 0.0
	var v: Variant = targets[pid]
	if typeof(v) == TYPE_FLOAT or typeof(v) == TYPE_INT:
		return float(v)
	return 0.0


## 因子几何解析（批Q 资产化）：shape.asset 优先（SVG 资产库按 id 分配），退回内联 path。
func _factor_shape_pts(f: Dictionary) -> Dictionary:
	var sh: Dictionary = f.get("shape", {}) if typeof(f.get("shape")) == TYPE_DICTIONARY else {}
	var aid := str(sh.get("asset", ""))
	if not aid.is_empty() and svg_assets.has(aid):
		var ad: Dictionary = svg_assets[aid]
		return _parse_path_pts(str(ad.get("d", "")))
	return _parse_path_pts(str(sh.get("path", "")))


## 路线条目几何解析（批Q 资产化）：routes[].asset 优先，退回内联 d（标注 ann 仍属条目本身）。
func _route_entry_geo(entry: Dictionary) -> Dictionary:
	var aid := str(entry.get("asset", ""))
	if not aid.is_empty() and svg_assets.has(aid):
		var ad: Dictionary = svg_assets[aid]
		var out: Dictionary = entry.duplicate()
		out["d"] = str(ad.get("d", ""))
		return out
	return entry


## 现象覆盖形状顶点（批Q 资产化）：shape.type == "svg" 时按 shape.asset 取**本地 km 坐标**
## 折线（x=东向 km，y=北向 km，绕实例中心），×scale 后做多边形覆盖判定。
func _svg_shape_km(phen: Dictionary, scl: float) -> PackedVector2Array:
	var shape: Dictionary = phen.get("shape", {}) if typeof(phen.get("shape")) == TYPE_DICTIONARY else {}
	if str(shape.get("type", "ellipse")) != "svg":
		return PackedVector2Array()
	var aid := str(shape.get("asset", ""))
	if aid.is_empty() or not svg_assets.has(aid):
		return PackedVector2Array()
	var pts: PackedVector2Array = _parse_path_pts(str(svg_assets[aid].get("d", "")))["pts"]
	if scl != 1.0:
		for k in pts.size():
			pts[k] = pts[k] * scl
	return pts


## 因子随机（批复：正态/线性、逐实例）。
static func _factor_rand(rng: RandomNumberGenerator, mode: String, strength: float) -> float:
	if mode == "linear":
		return rng.randf_range(1.0 - strength, 1.0 + strength)
	return clampf(rng.randfn(1.0, maxf(0.01, strength)), 0.1, 3.0)


## 实例逐时积分（批O 批复：每个气候推算每小时为一帧）：运动属于实例本体——无因子也按
## 路线时长行进（1 小时一帧）；因子在其上调制：点缓冲乘时间流速（拦截=冻结+就地收尾）、
## 点拖拽加位移矢量（drag_speed 保持 度/天，逐帧加 1/24）、伸缩改覆盖半轴；
## 修饰在日场中按 per-现象力度生效。形状动态随机（批O）：phen.shape_rand_km = 每小时
## 随机向量的模长上限（km，地图比例尺语义）；每帧生成「模长 [0,1)×strength、方向任意」
## 的向量，乘阻力 (1 − 离原始点距离 / ffv:dev 最远距离) 后推进，越界强制拉回——
## 越远阻力越大，逼近最远距离时阻力→∞。逐实例随机纯函数化，闩锁只在单次积分内部。
func _apply_factors(year: int, insts: Array) -> void:
	if insts.is_empty():
		return
	var parsed := {}
	for f in factors:
		var fid := str(f.get("id", ""))
		if not parsed.has(fid):
			parsed[fid] = _factor_shape_pts(f)
	for inst_v in insts:
		var inst: Dictionary = inst_v
		var rng := RandomNumberGenerator.new()
		rng.seed = hash("%s|%d|%s" % [world_id, int(inst["birth"]), "fac"])
		var life_days := float(inst["life"])
		var life_hours := life_days * 24.0
		var route: Dictionary = inst.get("route", {})
		var rverts: PackedVector2Array = route.get("verts", PackedVector2Array())
		var pid := str(inst["phen"].get("id", ""))
		# 形状动态随机（批O）：strength=每帧向量模长上限 km；D=逐顶点最远距离（ffv:dev）
		var strength_km := maxf(0.0, float(inst["phen"].get("shape_rand_km", 0.0)))
		var walk_rng := RandomNumberGenerator.new()
		walk_rng.seed = hash("%s|%d|walk" % [world_id, int(inst["birth"])])
		var ws: PackedFloat64Array = route.get("ws", PackedFloat64Array())
		var offs: Array = []
		for k in rverts.size():
			offs.append(Vector2.ZERO)  # 游走从原始点出发
		var off := Vector2.ZERO
		var scale_mul := 1.0
		var dead_hour := -1
		var hourly: Array = []
		var hour := 0
		var pt_h := 0.0
		var drag_latched := false
		var drag_vec := Vector2.ZERO
		var drag_until := -1
		var sc_latched := false
		while hour < int(ceil(life_hours)) and dead_hour < 0:
			var speed_mul := 1.0
			var drag_add := Vector2.ZERO
			for f in factors:
				var fid := str(f.get("id", ""))
				var kind := str(f.get("kind", ""))
				var targets: Dictionary = f.get("targets", {})
				if _factor_degree(targets, pid) <= 0.0:
					continue
				var power: Dictionary = f.get("power", {})
				var rand_cfg: Dictionary = f.get("rand", {})
				# 引擎乘数 = degree × 逐实例随机（批M 批复）
				var fr := _factor_rand(rng, str(rand_cfg.get("mode", "normal")),
						float(rand_cfg.get("strength", 0.3))) * _factor_degree(targets, pid)
				var sh: Dictionary = parsed.get(fid, {"pts": PackedVector2Array(), "closed": false})
				var pts: PackedVector2Array = sh["pts"]
				if pts.is_empty():
					continue
				# 因子形状=世界坐标（度）；实例当前帧中心 = 路线行进（路径小时）+ 游走 + 已积位移
				var pos: Dictionary
				if rverts.is_empty():
					pos = {"lat": float(inst.get("lat0", 0.0)) + off.y,
							"long": float(inst.get("lon0", 0.0)) + off.x}
				else:
					pos = _route_pos_time(route, pt_h, offs)
					pos.lat += off.y
					pos.long += off.x
				var center := Vector2(float(pos.long), float(pos.lat))
				var stroke := float(f.get("shape", {}).get("stroke_deg", 1.0))
				var inside := _pt_in_poly(center, pts) if sh["closed"] \
						else _dist_to_polyline(center, pts) <= maxf(0.01, stroke)
				var latched := false
				var crossed := false
				if not sh["closed"] and not latched:
					# 开放形状：帧行进线段与折线相交即触发（当前帧 → 下一帧投影位置连线）
					var pos2: Dictionary
					if rverts.is_empty():
						pos2 = {"lat": float(inst.get("lat0", 0.0)) + off.y,
								"long": float(inst.get("lon0", 0.0)) + off.x}
					else:
						pos2 = _route_pos_time(route, pt_h + speed_mul, offs)
						pos2.lat += off.y
						pos2.long += off.x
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
								dead_hour = hour + 1
						elif not sh["closed"] and (inside or crossed):
							latched = true
							speed_mul *= float(power.get("speed_mul", 1.0)) * fr
							if bool(power.get("intercept", false)) and speed_mul <= 0.02:
								dead_hour = hour + 1
					"drag":
						var dh := float(power.get("drag_heading", 90.0))
						var ds := float(power.get("drag_speed", 0.0)) * fr
						var dv := Vector2(cos(deg_to_rad(dh)) * ds, sin(deg_to_rad(dh)) * ds)
						if sh["closed"] and inside:
							drag_add += dv
						elif not sh["closed"] and (inside or crossed) and not drag_latched:
							drag_latched = true
							drag_vec = dv
							drag_until = hour + int(round(float(power.get("drag_days", 3.0)) * 24.0))
					"scale":
						if (sh["closed"] and inside) or (not sh["closed"] and (inside or crossed)):
							if not sc_latched:
								sc_latched = true
								scale_mul = float(power.get("scale_mul", 1.0)) * fr
					"modify":
						pass  # 修饰在日场（_phen_day_field）中按 per-现象力度生效，不走实例
					_:
						pass
			# 拖拽闩锁期：叠加位移矢量（drag_speed 语义保持 度/天 → 每帧加 1/24）
			if drag_latched and hour <= drag_until:
				drag_add += drag_vec / 24.0
			off += drag_add
			pt_h += speed_mul  # 路径时长推进（小时/帧）；拦截=冻结+就地收尾
			# 形状随机游走（批O）：每小时一帧——向量模长 U(0,1)×strength、方向任意；
			# 乘阻力 (1 − d/D)（越远阻力越大，逼近最远距离 → ∞），越界强制拉回
			if strength_km > 0.0:
				for k in rverts.size():
					var dk := float(ws[k]) if k < ws.size() else 0.0
					if dk <= 0.0:
						continue
					var wang := walk_rng.randf() * TAU
					var step := Vector2(cos(wang), sin(wang)) * walk_rng.randf() * strength_km
					var cur: Vector2 = offs[k]
					# 批Q 批复：以「该点↔原始点」连线为 X 轴、垂线为 Y 轴做局部直角坐标系，
					# **背离原始点的径向分量**才受越远越大的阻力 (1 − d/D)；切向与向内分量自由。
					if cur == Vector2.ZERO:
						offs[k] = cur + step  # 原始点：d=0 无阻力概念（避免 project(零向量)→NaN）
					else:
						var to_origin := -cur  # 指向原始点
						var radial := step.project(to_origin)
						var eff := step - radial  # 切向分量：自由
						if radial.dot(to_origin) < 0.0:
							var resist := 1.0 - cur.length() / dk
							eff += radial * maxf(0.0, resist)  # 背离分量：受阻力
						else:
							eff += radial  # 向原点分量：自由
						offs[k] = cur + eff
					if (offs[k] as Vector2).length() > dk:
						offs[k] = (offs[k] as Vector2).normalized() * dk  # 飞跃强制拉回
			hourly.append({"pt": pt_h, "off": off, "scale": scale_mul, "walk": offs.duplicate()})
			hour += 1
			if dead_hour > 0 and hour >= dead_hour:
				break
		inst["hourly"] = hourly
		inst["scale_mul"] = scale_mul
		if dead_hour > 0:
			inst["life"] = minf(life_days, (float(dead_hour) + 12.0) / 24.0)  # 拦截：就地快速衰减


## 修饰因子的城市-日维度加成（批M：per-现象力度字典——形状覆盖城市即对该现象全期生效；
## 旧 targets 空字典 = 通配 1.0 兼容）。世界坐标静态形状，不随实例运动。
func _phen_modify_field(year: int, col: int, days: int, pid: String) -> Dictionary:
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
		var targets: Dictionary = f.get("targets", {})
		var deg := _factor_degree(targets, pid)
		if deg <= 0.0 and not targets.is_empty():
			continue
		if targets.is_empty():
			deg = 1.0  # 旧数据未声明目标 = 全部现象（兼容 M4 行为）
		var power: Dictionary = f.get("power", {})
		var rand_cfg: Dictionary = f.get("rand", {})
		var sh: Dictionary = _factor_shape_pts(f)
		if (sh["pts"] as PackedVector2Array).is_empty():
			continue
		var covered: bool = _pt_in_poly(center, sh["pts"]) if sh["closed"] \
				else _dist_to_polyline(center, sh["pts"]) <= maxf(0.01, float(f.get("shape", {}).get("stroke_deg", 1.0)))
		if not covered:
			continue
		var rng := RandomNumberGenerator.new()
		rng.seed = hash("%s|%d|%s|%s|modify" % [world_id, col, str(f.get("id", "")), pid])
		var fr := _factor_rand(rng, str(rand_cfg.get("mode", "normal")),
				float(rand_cfg.get("strength", 0.3))) * deg
		for d in range(1, days + 1):  # 批Y 勘误：与日场同口径（1 基）
			out["th"][d - 1] += float(power.get("thigh", 0.0)) * fr
			out["tl"][d - 1] += float(power.get("tlow", 0.0)) * fr
			out["cloud"][d - 1] += float(power.get("cloud", 0.0)) * fr
	return out


## 试运行/天气预报共用查询（批AA）：给定年、气候月序与现象 id，逐日返回该现象对
## 本城（引擎绑定的城市）的覆盖与包络强度。口径与 _phen_day_field 两遍式完全一致：
## 命中相位（A/D/无限延音）→ 释放尾（延音电平×(1−tr/R)）→ 高斯平滑（phen_smoothing）
## → 城市×月分担（气候表现-<id>，缺省 1.0）。只读、确定性——0.0.3 起可直接作为
## 「天气预报」的机制基底（同一 API 回答「某天某现象对某城的影响程度」）。
func phenomenon_month_timeline(year: int, col: int, phen_id: String) -> Dictionary:
	var days := 30
	var found_pi := -1
	if _cal_valid():
		for e in CalendarRules.layout(part, year):
			if int(e.mi) == col:
				days = int(e.days)
				break
	var out := {"entries": [], "hit_days": 0, "peak_env": 0.0,
			"first_day": -1, "last_day": -1, "found": false}
	if climate == null:
		return out
	for pi in phenomena.size():
		var ph: Dictionary = phenomena[pi] if typeof(phenomena[pi]) == TYPE_DICTIONARY else {}
		if str(ph.get("id", "")) == phen_id:
			found_pi = pi
			break
	if found_pi < 0:
		return out
	out["found"] = true
	var phen: Dictionary = phenomena[found_pi]
	var sens := climate.phen_sensitivity(phen_id, col)
	var life_n := life_norm(phen.get("life", {}))
	var s_lvl := clampf(float(life_n["sustain"]) / 256.0, 0.0, 1.0)
	var y_abs := _year_abs_start(year)
	var sigma := maxf(0.0, float(city.get("phen_smoothing", 0.0)))
	var c_lat := float(city.get("lati", 0.0))
	var c_long := float(city.get("long", 0.0))
	var insts: Array = _instances_for(year, phen, found_pi)
	_apply_factors(year, insts)
	var days_before := 0
	if _cal_valid():
		for e in CalendarRules.layout(part, year):
			if int(e.mi) >= col:
				break
			days_before += int(e.days)
	else:
		days_before = (col - 1) * 30
	var cov := PackedByteArray()
	cov.resize(days)
	var env_sum := PackedFloat64Array()
	env_sum.resize(days)
	for inst_v in insts:
		var inst: Dictionary = inst_v
		var cov_i := PackedByteArray()
		cov_i.resize(days)
		var fh := -1
		var lc := -1
		var life_days := float(inst["life"])
		for d in range(1, days + 1):  # 批Y 勘误：日序统一 1 基（d∈1..days）——0 基配 [d-1] 会整体偏移一天
			var abs_d := y_abs + days_before + d - 1
			var tt := float(abs_d) - float(inst["birth"])
			if tt < 0.0 or tt > life_days:
				continue
			if _instance_covers_city(inst, int(tt) - 1, c_lat, c_long):
				cov_i[d - 1] = 1
				cov[d - 1] = 1  # 批AA 勘误：共享覆盖表同步标记（hit_days/covered 读取用）
				if fh < 0:
					fh = d
				lc = d
		if fh < 0:
			continue
		var env_at := func(dd: int) -> float:
			if dd >= 1 and dd <= days and cov_i[dd - 1] == 1:
				return adsr_hold(float(dd - fh) * 24.0 + 12.0,
						float(life_n["attack"]), float(life_n["decay"]), s_lvl)
			if dd > lc:
				var tr := float(dd - lc - 1) * 24.0 + 12.0
				return s_lvl * clampf(1.0 - tr / maxf(0.01, float(life_n["release"])), 0.0, 1.0)
			return 0.0
		var ker := int(ceil(sigma * 2.0)) + 1
		for d in range(1, days + 1):
			var active := cov_i[d - 1] == 1
			var in_tail := (not active) and d > lc
			if not active and not in_tail:
				continue
			var w_raw := 0.0
			var w_sum := 0.0
			for k2 in range(-ker, ker + 1):
				var gk := 1.0
				if sigma > 0.01:
					gk = exp(-0.5 * float(k2 * k2) / (sigma * sigma))
				w_sum += gk
				w_raw += env_at.call(d - k2) * gk
			if w_sum > 0.0:
				w_raw /= w_sum
			if w_raw > 0.003:
				env_sum[d - 1] += w_raw
	for d in range(1, days + 1):
		var env := env_sum[d - 1] * sens
		var covered := cov[d - 1] == 1
		out["entries"].append({"day": d, "covered": covered, "env": env})
		if covered:
			out["hit_days"] += 1
			if out["first_day"] < 0:
				out["first_day"] = d
			out["last_day"] = d
		if env > float(out["peak_env"]):
			out["peak_env"] = env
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
	var mod_total := {"th": PackedFloat64Array(), "tl": PackedFloat64Array(), "cloud": PackedFloat64Array()}
	for d in days:
		mod_total["th"].append(0.0)
		mod_total["tl"].append(0.0)
		mod_total["cloud"].append(0.0)
	for pi in phenomena.size():
		var mpid := str(phenomena[pi].get("id", ""))
		if not phen_ids.has(mpid):
			continue  # 未声明的现象不进分担通道（批M：修饰也走现象通道）
		var mf: Dictionary = _phen_modify_field(year, col, days, mpid)
		for d in range(1, days + 1):
			mod_total["th"][d - 1] += float(mf["th"][d - 1])
			mod_total["tl"][d - 1] += float(mf["tl"][d - 1])
			mod_total["cloud"][d - 1] += float(mf["cloud"][d - 1])
	for inst_v in insts:
		var inst: Dictionary = inst_v
		var phen: Dictionary = inst["phen"]
		var pid := str(phen.get("id", ""))
		var rules: Dictionary = phen.get("rules", {}) \
				if typeof(phen.get("rules")) == TYPE_DICTIONARY else {}
		var shape: Dictionary = phen.get("shape", {}) \
				if typeof(phen.get("shape")) == TYPE_DICTIONARY else {}
		var axes: Array = shape.get("axes_km", [1000.0, 400.0])
		var ax := maxf(1.0, float(axes[0]) if axes.size() > 0 else 1000.0) * 0.5
		var by := maxf(1.0, float(axes[1]) if axes.size() > 1 else 400.0) * 0.5
		var sens := climate.phen_sensitivity(pid, col)
		if sens <= 0.0:
			continue
		var life_n := life_norm(phen.get("life", {}))
		var life_days := float(inst["life"])
		var s_lvl := clampf(float(life_n["sustain"]) / 256.0, 0.0, 1.0)
		# Pass 1（批Q 批复：Sustain 不放不结束）——先求覆盖表：命中日序与离开（覆盖终止）日序
		var cov := PackedByteArray()
		cov.resize(days)
		var first_hit := -1  # 该城被本实例命中（首次覆盖）的日序——包络 t=0（批M 批复）
		var last_cov := -1   # 覆盖终止日序——释放 R 从此起算（现象离开该城）
		# 本月的真实年内偏移（批Q 修正：原实现 y_abs+d−1 把每月都当首月回放，月 2+ 现象月历错位）
		var days_before := 0
		if _cal_valid():
			for e in CalendarRules.layout(part, year):
				if int(e.mi) >= col:
					break
				days_before += int(e.days)
		else:
			days_before = (col - 1) * 30
		for d in range(1, days + 1):  # 批Y 勘误：日序统一 1 基（原 0 基配 [d-1] 每月末日取上月值）
			var abs_d := y_abs + days_before + d - 1
			var t := float(abs_d) - float(inst["birth"])
			if t < 0.0 or t > life_days:
				continue
			if _instance_covers_city(inst, int(t) - 1, c_lat, c_long):
				cov[d - 1] = 1
				if first_hit < 0:
					first_hit = d
				last_cov = d
		if first_hit < 0:
			continue
		# 包络相位函数（核采样共用）：覆盖日 = 命中相位（A/D/**无限延音**）；
		# 离开后的释放尾 = 延音电平 × (1 − 释放小时/R)；覆盖中断日与其余 = 0
		var env_at := func(dd: int) -> float:
			if dd >= 1 and dd <= days and cov[dd - 1] == 1:
				return adsr_hold(float(dd - first_hit) * 24.0 + 12.0,
						float(life_n["attack"]), float(life_n["decay"]), s_lvl)
			if dd > last_cov:
				var tr := float(dd - last_cov - 1) * 24.0 + 12.0
				return s_lvl * clampf(1.0 - tr / maxf(0.01, float(life_n["release"])), 0.0, 1.0)
			return 0.0
		# Pass 2：权重累计——覆盖日与释放尾日生效；σ=phen_smoothing 高斯模糊跨日平滑
		for d in range(1, days + 1):
			var active := cov[d - 1] == 1
			var in_tail := (not active) and d > last_cov
			if not active and not in_tail:
				continue
			var w_raw := 0.0
			var w_sum := 0.0
			var ker := int(ceil(sigma * 2.0)) + 1
			for k in range(-ker, ker + 1):
				var gk := 1.0
				if sigma > 0.01:
					gk = exp(-0.5 * float(k * k) / (sigma * sigma))
				w_sum += gk  # 相位外 = 包络 0，仍计入归一化（平滑 = 真实强度的核平均）
				w_raw += env_at.call(d - k) * gk
			if w_sum > 0.0:
				w_raw /= w_sum
			if w_raw <= 0.003:
				continue
			var w := w_raw * sens
			var gi := d - 1
			out["gate"][gi] *= clampf(1.0 + float(rules.get("rain_bias", 0.0)) * w, 0.05, 8.0)
			out["th"][gi] += float(rules.get("temp_high", 0.0)) * w
			out["tl"][gi] += float(rules.get("temp_low", 0.0)) * w
			out["cloud"][gi] += float(rules.get("cloud", 0.0)) * w
	for d in range(1, days + 1):
		out["th"][d - 1] += float(mod_total["th"][d - 1])
		out["tl"][d - 1] += float(mod_total["tl"][d - 1])
		out["cloud"][d - 1] += float(mod_total["cloud"][d - 1])
	return out


## 该实例当日（正午帧）是否覆盖城市（椭圆 km 判定；批Q 从日场抽出供两遍式复用）。
func _instance_covers_city(inst: Dictionary, di: int, c_lat: float, c_long: float) -> bool:
	var st: Dictionary = _instance_state_at(inst, di)
	var off: Vector2 = st.off
	var scl := float(st.scale)
	var shape: Dictionary = inst["phen"].get("shape", {}) \
			if typeof(inst["phen"].get("shape")) == TYPE_DICTIONARY else {}
	var pos: Dictionary
	var rt: Dictionary = inst.get("route", {})
	var rverts: PackedVector2Array = rt.get("verts", PackedVector2Array())
	if rverts.is_empty() and not rt.is_empty():
		# 批Z 闭环：声明了路线但一条都没画（空 d）= 现象不覆盖任何城市
		# （静态回退仅限「本就没有路线」的驻留现象——空路线不再产生幻影覆盖）
		return false
	if rverts.is_empty():
		pos = _instance_pos_static(inst, off)
	else:
		pos = _instance_pos_at(inst, di)
	var pos_lat := float(pos.lat)
	var pos_long := float(pos.long)
	var dlat := c_lat - pos_lat
	var dlong := wrapf(c_long - pos_long, -180.0, 180.0)
	var dx := dlong * 111.32 * cos(deg_to_rad(0.5 * (c_lat + pos_lat)))
	var dy := dlat * 110.57
	if str(shape.get("type", "ellipse")) == "svg":
		# SVG 覆盖形状（批Q 资产化）：本地 km 多边形（x=东向 km，y=北向 km）绕实例中心
		var poly := _svg_shape_km(inst["phen"], scl)
		if poly.size() >= 3:
			return _pt_in_poly(Vector2(dx, dy), poly)
	var axes: Array = shape.get("axes_km", [1000.0, 400.0])
	var ax := maxf(1.0, float(axes[0]) if axes.size() > 0 else 1000.0) * 0.5
	var by := maxf(1.0, float(axes[1]) if axes.size() > 1 else 400.0) * 0.5
	var ax2 := ax * scl
	var by2 := by * scl
	return (dx * dx) / (ax2 * ax2) + (dy * dy) / (by2 * by2) <= 1.0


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
		for d in range(1, days + 1):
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
			for d in range(1, days + 1):
				if absf(float(phen_field[dim][d - 1])) > 0.01:
					hit_sum += float(phen_field[dim][d - 1])
				else:
					bg_n += 1
			if hit_sum != 0.0 and bg_n > 0:
				var shift := -comp * hit_sum / float(bg_n)
				for d in range(1, days + 1):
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
