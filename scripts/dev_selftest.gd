extends SceneTree

const FfvRoutes := preload("res://scripts/ffv_routes.gd")
## 开发自检（不随游戏运行，headless 执行）：
##   godot --headless --path . --script res://scripts/dev_selftest.gd
## 覆盖：CSV 解析（两种列排布/表头跳过）、全年逐日生成、记录钳制、
## 日期推进（平/闰年）、跨月加权、确定性、世界随机、投影（含新经纬范围模型）、
## 界面语言（UiText 翻译/清单/译文覆盖）、语言字体。

var _fails := 0


func _init() -> void:
	print("== 幻想气象局 dev_selftest ==")

	# —— 1. 真实 CSV 解析 ——
	var cd := ClimateData.load_from_file("res://Climate/myksolonia.csv")
	_check(cd != null, "读取 Climate/myksolonia.csv")
	if cd == null:
		_finish()
		return
	_check(cd.monthly.size() == 11, "10 个语义键 + 1 个原始未映射键（实际 %d）" % cd.monthly.size())
	_check(cd.extra_keys.size() == 1, "未映射键 1 个（气候表现-*，实际 %d）" % cd.extra_keys.size())
	var sun: PackedFloat64Array = cd.monthly.get("sunshine", PackedFloat64Array())
	_check(sun.size() == 12, "sunshine 有 12 个月值（实际 %d）" % sun.size())
	if sun.size() == 12:
		_check(is_equal_approx(sun[7], 275.6), "8 月日照 = 275.6（实际 %.1f）" % sun[7])
	_check(cd.month_value("high_temp", 7) > 30.0,
			"7 月平均日高温 > 30（实际 %.1f）" % cd.month_value("high_temp", 7))
	_check(is_nan(cd.month_value("high_temp", 0)), "month=0 应返回 NAN")
	_check(is_nan(cd.month_value("不存在的键", 7)), "不存在的键应返回 NAN")

	# —— 2. 键在首列的排布 + 表头跳过 ——
	var d2 := ClimateData.new()
	var row_key_first := PackedStringArray(["平均日高温",
			"5", "6", "7", "8", "9", "10", "11", "12", "13", "14", "15", "16"])
	var row_header := PackedStringArray(
			["1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "月份", ""])
	var row_header_en := PackedStringArray(
			["month", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "月份"])
	_check(ClimateData._parse_row(row_header, d2) == false, "月份表头行应被跳过")
	_check(ClimateData._parse_row(row_header_en, d2) == false, "英文表头行（month 前缀）应被跳过")
	_check(ClimateData._parse_row(row_key_first, d2), "键在首列的行应可解析")
	_check(d2.monthly.has("high_temp"), "键在首列解析出 high_temp")

	# —— 3. 全年逐日生成（2087 平年）——
	var eng := WeatherEngine.new(cd)
	var counts := {0: 0, 1: 0, 2: 0}
	var date := {"year": 2087, "month": 1, "day": 1}
	var days_2087 := 0
	while date.year == 2087:
		var rep := eng.day_report(date.year, date.month, date.day)
		_check_day(cd, date, rep)
		counts[rep["sky"]] += 1
		days_2087 += 1
		date = WeatherEngine.next_date(date.year, date.month, date.day)
	_check(days_2087 == 365, "2087 年应推进 365 天（实际 %d）" % days_2087)
	_check(date.year == 2088 and date.month == 1 and date.day == 1, "应推进到 2088-01-01")

	# —— 4. 平/闰年日期推进 ——
	var d229 := WeatherEngine.next_date(2088, 2, 28)
	_check(d229.month == 2 and d229.day == 29, "2088（闰年）2 月 28 日次日为 2 月 29 日")
	var d301 := WeatherEngine.next_date(2087, 2, 28)
	_check(d301.month == 3 and d301.day == 1, "2087（平年）2 月 28 日次日为 3 月 1 日")

	# —— 5. 理想日曲线（气候现象实现案 T2，批复 §五-8：任何一天不得有阶跃）——
	var dec_high: float = cd.month_value("high_temp", 12)
	var jan_high: float = cd.month_value("high_temp", 1)
	var b_last: float = eng._blend("high_temp", 12, 31, 2087)
	var b1: float = eng._blend("high_temp", 1, 1, 2087)
	_check(is_equal_approx(b_last, b1),
			"月界两侧同值（12-31 = 1-01 = %.3f，无日阶跃）" % b_last)
	_check(absf(b_last - 0.5 * (dec_high + jan_high)) < 0.05 * absf(dec_high - jan_high) + 0.01,
			"月界权重 ≈ 0.5/0.5（跨月过渡到邻月）")
	var b15: float = eng._blend("high_temp", 1, 15, 2087)
	_check(absf(b15 - jan_high) < 0.02 * absf(dec_high - jan_high) + 0.01,
			"月中 ≈ 本月纯值（中心距残差可忽略）")

	# —— 6. 确定性 ——
	var a := eng.day_report(2087, 7, 15)
	var b := eng.day_report(2087, 7, 15)
	_check(a == b, "同一天两次生成结果一致")

	# —— 7. 分布合理性（M2 门限机制：E[雨日]=Σ raint，容许自然方差）+ 样例打印 ——
	var expected_rain := 0
	for m in range(1, 13):
		expected_rain += clampi(roundi(cd.month_value("rain_days", m)), 0, WeatherEngine._days_in_month(2087, m))
	_check(absi(counts[2] - expected_rain) <= 15,
			"全年雨日数 ≈ Σ rain_days（实际 %d / 期望 %d，门限自然方差）" % [counts[2], expected_rain])
	var s := eng.day_report(2087, 7, 15)
	print("样例 2087-07-15：sky=%d high=%.1f low=%.1f rain=%.0f%%" % [
		s["sky"], s["high"], s["low"], s["rain_prob"] * 100.0])
	print("全年分布：晴 %d / 阴 %d / 雨 %d" % [counts[0], counts[1], counts[2]])

	# —— 8. MiniYaml 与设置存取 ——
	var yaml_data := {"cities": {"myksolonia": "样例名", "quoted": "带\"引号"},
			"ui": {"关闭": "Close", "res://x": "带冒号的键"}}
	var yaml_back := MiniYaml.parse(MiniYaml.dumps(yaml_data))
	_check(yaml_back.errors.is_empty(), "MiniYaml 序列化可回读且无错误")
	_check(yaml_back.data.get("cities", {}).get("myksolonia", "") == "样例名", "MiniYaml 回读中文值")
	_check(yaml_back.data.get("ui", {}).get("res://x", "") == "带冒号的键",
			"键里的冒号（后不跟空格）不当作分隔符")
	var yaml_parse2 := MiniYaml.parse("# 注释行\nworlds:\n  default: 现实世界\n")
	_check(yaml_parse2.errors.is_empty() and yaml_parse2.data.get("worlds", {}).get("default", "") == "现实世界",
			"MiniYaml 解析注释与分组")
	var yaml_bad := MiniYaml.parse("top_value: 1\n")
	_check(not yaml_bad.errors.is_empty(), "MiniYaml 拒绝顶层键值")

	SettingsStore.ensure_defaults()
	_check(SettingsStore.list_city_ids().size() >= 2, "检测到至少两座城市 CSV")
	_check(not SettingsStore.list_world_ids().has("default.phenomena"),
			"世界列表不含现象文件（list_world_ids 排除 *.phenomena.json）")
	var city_defaults := SettingsStore.CITY_DEFAULTS.duplicate(true)
	_check(city_defaults.has("anchor") and city_defaults.has("map_x") and city_defaults.has("map_y"),
			"城市骨架含锚定字段（anchor / map_x / map_y）")
	_check(str(SettingsStore.PREFS_DEFAULTS.get("ui_lang", "")) == "zh", "偏好骨架含界面语言 ui_lang")
	# 世界 JSON 回写测试：只写**临时世界文件**，用后即删——自检不得改写用户的真实数据
	var tw := "__selftest_world__"
	var tw_path := SettingsStore.worlds_dir().path_join(tw + ".json")
	_check(not FileAccess.file_exists(tw_path), "测试世界文件事先不存在（否则上次自检中途失败）")
	var w: Dictionary = SettingsStore.load_world("__no_such_world__")
	w["seed"] = "selftest"
	w["base_times"] = [{"id": "selftest_only", "offset_minutes": 30}]
	w["map"] = MapProjection.normalized({"center_long": 90.0})
	_check(SettingsStore.save_world(tw, w) == OK, "保存世界 JSON（临时世界）")
	var w2 := SettingsStore.load_world(tw)
	_check(w2.base_times.size() == 1 and str(w2.base_times[0].get("id", "")) == "selftest_only",
			"世界 JSON 回读：基准时间")
	_check(str(w2["seed"]) == "selftest", "世界 JSON 回读：种子字段")
	var w2_map: Dictionary = w2["map"]
	_check(is_equal_approx(float(w2_map.get("center_long", 0.0)), 90.0), "map 字段随世界 JSON 往返")
	_check(w2_map.has("lat_top") and w2_map.has("lat_bottom") and w2_map.has("lon_span"),
			"map 字段补全新骨架（lat_top / lat_bottom / lon_span）")
	DirAccess.remove_absolute(tw_path)
	_check(not FileAccess.file_exists(tw_path), "测试世界文件已删除")
	var city := SettingsStore.load_city("myksolonia")
	_check(city.has("long") and city.has("wallpaper") and city.has("effects"),
			"城市默认骨架字段齐全")
	_check(SettingsStore.city_display_name("myksolonia") != "", "城市本地化名可读")

	# —— 9. 世界随机搭台（WorldRng）——
	_check(WorldRng.stable_day_number(1970, 1, 2) == 0, "历法锚点日序为 0")
	_check(WorldRng.stable_day_number(1970, 1, 1) == 1, "锚点前一日镜像为 1（绕锚点折返）")
	_check(WorldRng.mirror_minutes(-90) == 90 and WorldRng.mirror_minutes(30) == 30,
			"时间轨分钟镜像（双轨：与日期轨无关）")
	var dn_old := WorldRng.stable_day_number(1862, 6, 15)
	_check(dn_old > 0, "锚点前日期镜像为正（%d）" % dn_old)
	_check(WorldRng.stable_day_number(1800, 6, 15) > dn_old, "越早的日期镜像后越大")
	_check(WorldRng.mirror_year(1862) == 2078, "年折返示例：1862 → 1970+(1970-1862) = 2078")
	var nc1 := WorldRng.name_code("default")
	_check(nc1 == WorldRng.name_code("default"), "世界名数字码恒定")
	_check(WorldRng.name_code("earth") != nc1, "不同世界名数字码不同")
	_check(WorldRng.name_code("") == WorldRng.NAME_CODE_EMPTY, "空世界名给确定性兜底码")
	var seeds := WorldRng.world_seeds("default", 10240, 6, 15)
	_check(seeds.year_seed != seeds.month_seed and seeds.month_seed != seeds.day_seed,
			"三层种子互不相同")
	var seeds2 := WorldRng.world_seeds("default", 10240, 6, 16)
	_check(seeds.day_seed != seeds2.day_seed and seeds.year_seed == seeds2.year_seed,
			"跨日：日种子变化而年种子不变")
	var noise_a := WorldRng.city_noise("default", 31.2, 121.5)
	var noise_b := WorldRng.city_noise("default", 31.3, 121.6)
	_check(absf(noise_a - noise_b) < 0.1, "相邻坐标噪点平滑（%.3f vs %.3f）" % [noise_a, noise_b])
	var noise_wrap1 := WorldRng.city_noise("default", 10.0, 179.95)
	var noise_wrap2 := WorldRng.city_noise("default", 10.0, -179.95)
	_check(absf(noise_wrap1 - noise_wrap2) < 0.1,
			"180° 经线两侧噪点连续（±0.1，实测 %.3f）" % absf(noise_wrap1 - noise_wrap2))

	# —— 10. m3：月度确定性生成（雨日锁定/降水对账/距平零和/露点）——
	var world_data := SettingsStore.load_world("Novera")
	world_data["monthly_total_strength"] = 1.0
	var eng3 := WeatherEngine.new(cd, "Novera", world_data, {"lati": 31.2, "long": 121.5})
	var mr := eng3.month_report(2087, 7)
	_check(absi(mr.rain_target - 26) <= 6,
			"7 月雨日 ≈ 26 天（raint=25.6，实际 %d，门限自然方差）" % mr.rain_target)
	var precip_sum := 0.0
	for e in mr.day_entries:
		precip_sum += e.precip_mm
	_check(absf(precip_sum - mr.precip_total) < mr.precip_total * 0.45,
			"门限月总量 ≈ rmean×年降水比（%.1f vs %.1f，单月统计波动）" % [precip_sum, mr.precip_total])
	var mean_a := 0.0
	for e in mr.day_entries:
		mean_a += e.anomaly
	mean_a /= mr.day_entries.size()
	_check(absf(mean_a) < 0.001, "温度距平零和（月积温凑齐，均值残差 %.6f）" % mean_a)
	var mr2 := eng3.month_report(2087, 7)
	_check(mr == mr2, "月度生成确定性（两次一致）")
	var mr_next_year := eng3.month_report(2088, 7)
	_check(mr != mr_next_year, "年度种子生效：跨年同月结果不同")
	for t in [-10.0, 0.0, 20.0, 35.0]:
		for rh in [20.0, 50.0, 80.0]:
			var td: float = WeatherEngine._dewpoint_from(t, rh)
			var back: float = WeatherEngine._rh_from(t, td)
			_check(absf(back - rh) < 0.5, "露点往返 t=%.0f rh=%.0f → %.1f%%" % [t, rh, back])

	# —— 11. 图表随机柏林面 + 世界时钟换算 ——
	var fs0 := WorldRng.field_seed(12345, 0)
	var fs1 := WorldRng.field_seed(12345, 1)
	_check(fs0 == WorldRng.field_seed(12345, 0), "函数图种子恒定（十六进制插入法）")
	_check(fs0 != fs1, "不同函数图 id 种子不同")
	var ft := WorldRng.chart_field("Novera", WorldRng.FIELD_TEMPERATURE, 31.2, 121.5)
	var ft2 := WorldRng.chart_field("Novera", WorldRng.FIELD_TEMPERATURE, 31.3, 121.6)
	_check(absf(ft - ft2) < 0.1, "温度面相邻坐标平滑（%.3f vs %.3f）" % [ft, ft2])
	var fc := WorldRng.chart_field("Novera", WorldRng.FIELD_CLOUD, 31.2, 121.5)
	var fw := WorldRng.chart_field("Novera", WorldRng.FIELD_WIND, 31.2, 121.5)
	_check(fc != fw, "云量面与风面互相独立")
	var ft_time := WorldRng.chart_field("Novera", WorldRng.FIELD_TEMPERATURE, 31.2, 121.5, 6.0)
	_check(ft != ft_time, "时间轴调试参数生效（4D 面可选演进）")
	_check(absf(WorldRng.chart_field("Novera", WorldRng.FIELD_TEMPERATURE, 31.2, 121.5, 0.0) - ft) < 1e-9,
			"时间轴 0 = 静态面（默认行为不变）")
	var dt0 := WorldRng.display_datetime(0.0, 0, 0)
	_check(dt0.year == 1970 and dt0.month == 1 and dt0.day == 1 and dt0.hour == 0, "历法零点换算")
	var dt_tz := WorldRng.display_datetime(0.0, 420, 0)
	_check(dt_tz.hour == 7, "时区叠加 +420 分 → 07:00")
	var dt_cal := WorldRng.display_datetime(0.0, 0, 3000277)
	_check(dt_cal.year > 10000, "历法锚定 +3000277 天 → 万年历（%d 年）" % dt_cal.year)

	# —— 12. 地图投影（新经纬范围模型；对账《纬度高度计算.py》：画布 2048、±70°）——
	var mcfg := MapProjection.normalized({"projection": "mercator", "lat_limit": 70.0, "center_long": 0.0})
	_check(mcfg["projection"] == "mercator" and mcfg["image"] == "", "地图配置补全骨架")
	_check(is_equal_approx(float(mcfg["lat_top"]), 70.0) and is_equal_approx(float(mcfg["lat_bottom"]), -70.0),
			"旧字段 lat_limit 迁移为上下缘纬度（±70）")
	_check(is_equal_approx(float(mcfg["lon_span"]), 360.0), "默认覆盖整圈经度")
	_check(not mcfg.is_read_only(), "地图配置可写（常量容器须深拷贝）")
	_check(absf(MapProjection.mercator_y(70.0) - 1.735415162669) < 1e-9, "墨卡托 y(70°) = 1.735415")
	# 期望值由《纬度高度计算.py》原式算出：pixel_y = (H/2)·(1 − y/y_max)，H = 2048
	var ref := {
		66.57: 95.667211, 45.0: 503.936229, 35.5: 632.481461, 0.0: 1024.0,
		-30.0: 1348.123878, -66.57: 1952.332789, -70.0: 2048.0, 70.0: 0.0,
	}
	for lat in ref:
		var py := MapProjection.to_uv(float(lat), 0.0, mcfg).y * 2048.0
		_check(absf(py - float(ref[lat])) < 1e-4,
				"墨卡托对账 Python 工具：纬度 %.2f° → %.6f（期望 %.6f）" % [float(lat), py, float(ref[lat])])
	# 往返：Vector2 分量是 32 位浮点，u/v 过一遍有 ~1e-6° 的舍入噪声，
	# 断言取 1e-4°（≈11 米，远小于城市坐标 0.01° 的取整精度）
	for lat in [-65.0, -45.5, -12.3, 0.0, 0.7, 33.3, 59.9, 65.0]:
		for lon in [-180.0, -179.0, -90.0, -0.5, 0.0, 0.5, 121.47, 179.9]:
			var back := MapProjection.from_uv(MapProjection.to_uv(float(lat), float(lon), mcfg), mcfg)
			var dlon := MapProjection.wrap_long(back.y - float(lon))
			_check(absf(back.x - float(lat)) < 1e-4 and absf(dlon) < 1e-4,
					"墨卡托往返 lat=%.1f lon=%.2f" % [float(lat), float(lon)])
	var c150 := MapProjection.normalized({"center_long": 150.0})
	_check(is_equal_approx(MapProjection.to_uv(0.0, 150.0, c150).x, 0.5), "中央经线 150°：150° 落在图片正中")
	_check(is_equal_approx(MapProjection.to_uv(0.0, 0.0, c150).x, 0.5 - 150.0 / 360.0),
			"中央经线 150°：0° 经线在 1/12 处")
	_check(is_equal_approx(MapProjection.to_uv(0.0, 180.0, c150).x, MapProjection.to_uv(0.0, -180.0, c150).x),
			"±180° 映射到同一处（经度环绕）")
	_check(is_equal_approx(MapProjection.center_long_for_zero_at(0.25, mcfg), 90.0), "0° 经线点在 1/4 处 → 中央经线 90°")
	_check(is_equal_approx(MapProjection.center_long_for_zero_at(0.75, mcfg), -90.0), "0° 经线点在 3/4 处 → 中央经线 −90°")
	# 非整圈经度：span 120、中央 60 → u=0.25 处经度 30；u 越出 0..1 = 空位
	var s120 := MapProjection.normalized({"center_long": 60.0, "lon_span": 120.0})
	_check(is_equal_approx(MapProjection.from_uv(Vector2(0.25, 0.5), s120).y, 30.0),
			"覆盖 120°：u=0.25 → 经度 30°")
	_check(MapProjection.to_uv(0.0, 180.0, s120).x > 1.0, "覆盖 120°：圈外经度的 u 越出 1（空位）")
	_check(is_equal_approx(MapProjection.center_long_for_zero_at(0.25, s120), 30.0),
			"覆盖 120°：点选 0° 经线按 span 换算")
	# 上下不对称 + 点选赤道：赤道挪到 v=0.25 时比例尺（窗口差）不变
	var asym := MapProjection.normalized({"lat_top": 60.0, "lat_bottom": -40.0})
	var d_before := MapProjection.mercator_y(60.0) - MapProjection.mercator_y(-40.0)
	var moved := MapProjection.lat_window_for_equator_at(0.25, asym)
	var d_after := MapProjection.mercator_y(float(moved["lat_top"])) - MapProjection.mercator_y(float(moved["lat_bottom"]))
	_check(absf(d_after - d_before) < 1e-6, "点选赤道保持比例尺（窗口差 %.6f → %.6f）" % [d_before, d_after])
	_check(absf(MapProjection.equator_v(moved) - 0.25) < 1e-4, "赤道落在点选的位置（v=0.25）")
	# 按图片比例推算（真墨卡托图纵横比例尺一致）
	var sq := MapProjection.lat_window_from_aspect(2048, 2048, MapProjection.normalized({}))
	_check(absf(float(sq["lat_top"]) - 85.051129) < 1e-3 and absf(float(sq["lat_bottom"]) + 85.051129) < 1e-3,
			"方图整圈 → ±85.051°（实际 +%.3f / −%.3f）" % [float(sq["lat_top"]), float(sq["lat_bottom"])])
	var half := MapProjection.lat_window_from_aspect(4096, 2048, MapProjection.normalized({}))
	_check(absf(float(half["lat_top"]) - 66.513) < 0.01,
			"4096×2048 整圈 → ±66.51°（实际 %.3f，用户的参考图口径）" % float(half["lat_top"]))
	var ec120 := MapProjection.normalized({"projection": "equirectangular", "center_long": 60.0, "lon_span": 120.0})
	var half_span := MapProjection.lat_window_from_aspect(2048, 2048, ec120)
	_check(absf(float(half_span["lat_top"]) - 60.0) < 0.01 and absf(float(half_span["lat_bottom"]) + 60.0) < 0.01,
			"等距圆柱 span 120 方图 → ±60°（实际 +%.3f / −%.3f）" % [float(half_span["lat_top"]), float(half_span["lat_bottom"])])
	var ecfg := MapProjection.normalized({"projection": "equirectangular"})
	_check(is_equal_approx(float(ecfg["lat_top"]), 90.0) and is_equal_approx(float(ecfg["lat_bottom"]), -90.0),
			"等距圆柱默认图高 ±90°（与旧版行为一致）")
	_check(MapProjection.to_uv(90.0, 0.0, ecfg).y == 0.0 and MapProjection.to_uv(-90.0, 0.0, ecfg).y == 1.0,
			"等距圆柱：±90° 铺满图高")
	_check(is_equal_approx(MapProjection.to_uv(45.0, 0.0, ecfg).y, 0.25), "等距圆柱：45°N 在 1/4 高")

	# —— 13. 设置存取：缺键的默认值必须可写且互不共享 ——
	var wa := SettingsStore.load_world("__no_such_world__")
	var wb := SettingsStore.load_world("__no_such_world__")
	_check(not (wa["base_times"] as Array).is_read_only(), "缺键的数组默认值可写")
	(wa["base_times"] as Array).append({"id": "probe"})
	_check((wa["base_times"] as Array).size() == 1 and (wb["base_times"] as Array).is_empty(),
			"默认值深拷贝：两次加载互不共享")
	var wa_map: Dictionary = wa["map"]
	wa_map["lat_top"] = 33.0
	var wb_map: Dictionary = wb["map"]
	_check(wb_map.is_empty() and not wa_map.is_empty(), "map 默认值互不共享（另一份仍是空骨架）")
	_check(is_equal_approx(float(MapProjection.normalized(wb_map)["lat_top"]), 70.0),
			"空 map 经 normalized 补全后 lat_top 为默认 70")
	_check(SettingsStore.WORLD_DEFAULTS.has("map"), "世界骨架含 map 字段")

	# —— 14. 偏好文件（临时文件，用后即删）——
	var pp := "user://ff_selftest_prefs.json"
	SettingsStore._save_json(pp, {"default_city": "myksolonia", "panel_opacity": 2.0, "ui_lang": "en"})
	var pr := SettingsStore._load_json(pp, SettingsStore.PREFS_DEFAULTS)
	_check(pr["default_city"] == "myksolonia" and pr["last_city"] == ""
			and typeof(pr["city_name_lang"]) == TYPE_STRING and str(pr["ui_lang"]) == "en",
			"偏好加载：文件值与默认骨架合并（含 ui_lang）")
	_check(is_equal_approx(float(pr["panel_opacity"]), 2.0), "偏好原始值读回（钳制在 load_preferences）")
	DirAccess.remove_absolute(pp)

	# —— 15. 界面语言（UiText：翻译 / 回退 / 宽容格式化 / 清单 / 译文覆盖）——
	var srcs: Dictionary = UiText.scan_sources()
	_check(srcs.size() > 200, "界面字符串清单扫出 %d 条（>200）" % srcs.size())
	var bad_keys := 0
	for k in srcs:
		var ks := str(k)
		if ks != ks.strip_edges() or ks.contains(": ") or ks.contains("\n"):
			bad_keys += 1
	_check(bad_keys == 0, "清单键都可作为受限 YAML 的键（无首尾空格/冒号空格/换行）")
	for lang in ["en", "ja"]:
		var aud: Dictionary = UiText.audit(lang)
		var miss: int = (aud["missing"] as Dictionary).size()
		var stale: int = (aud["stale"] as Dictionary).size()
		_check(miss == 0, "%s 译文覆盖：缺 %d 条（清单 %d 条）" % [lang, miss, int(aud["sources"])])
		_check(stale == 0, "%s 译文无失效键（清单里已不存在的）" % lang)
	# 临时语言文件：翻译生效、缺条目回退原文、zh 的 ui 组可改中文措辞
	var tmp_lang_path := SettingsStore.loc_path("__selftest__")
	SettingsStore.save_localization_file(tmp_lang_path, {"ui": {"关闭": "CLOSED", "没有这句": "NOPE"}})
	UiText.set_language("__selftest__")
	_check(UiText.t("关闭") == "CLOSED", "界面译文生效（临时语言）")
	_check(UiText.t("偏好设置") == "偏好设置", "缺译文回退中文原文")
	_check(UiText.f("城市：%s", ["X"]) == "城市：X", "未翻译的格式串原样套参数")
	_check(UiText.format("%d 只 = %.1f 只", [3, 3]) == "3 只 = 3.0 只", "类型不匹配时安全转换")
	_check(UiText.format("%s-%s", ["a"]) == "a-%s", "参数不够时占位符原样保留")
	_check(UiText.format("100%% %s", ["ok"]) == "100% ok", "%% 转义")
	SettingsStore._loc_cache.erase(tmp_lang_path)
	DirAccess.remove_absolute(tmp_lang_path)
	var zh_ui: Dictionary = SettingsStore.load_localization().data.get("ui", {})
	UiText.set_language("zh")
	_check(UiText.t("关闭") == "关闭", "回退 zh：无 ui 组时返回原文")

	# —— 16. 语言定义与字体（临时定义，用后即删；Xnidnise 字体覆盖格鲁吉亚文区）——
	var tl := "__selftest__"
	var def_path := SettingsStore.language_def_path(tl)
	SettingsStore.save_language_def(tl, {"name": "自检语", "font": "res://fictlanguages/fonts/Xnidnise_italic-Regular.ttf"})
	_check(SettingsStore.language_display_name(tl) == "自检语", "语言定义 name 生效")
	var f := SettingsStore.language_font(tl)
	_check(f != null, "语言字体加载成功")
	if f != null:
		_check(f.has_char(0x10E5), "字体覆盖格鲁吉亚文 U+10E5（Unicode 原文映射）")
		_check((f.fallbacks as Array).size() == 1, "字体回退链挂在界面默认字体上")
	SettingsStore._font_cache.clear()
	SettingsStore.save_language_def(tl, {"name": "", "font": ""})
	_check(SettingsStore.language_display_name(tl) == tl, "name 留空显示语言代码")
	SettingsStore._font_cache.clear()
	DirAccess.remove_absolute(def_path)
	SettingsStore.invalidate_localization_cache()

	# —— 17. m3.9 收官：城市锚定迁移 / 单实例锁 ——
	_check(str(SettingsStore.load_city("__no_such_city__").get("anchor", "")) == "map",
			"新城市（无文件）默认锚定图上位置（收官批复）")
	var legacy_path := SettingsStore.cities_dir().path_join("__selftest_city__.json")
	SettingsStore._save_json(legacy_path, {"world": "Novera", "lati": 1.0, "long": 2.0})  # 旧式：无 anchor
	_check(str(SettingsStore.load_city("__selftest_city__").get("anchor", "")) == "latlong",
			"旧城市文件缺 anchor → 迁移为经纬度锁定（不挪老城市）")
	DirAccess.remove_absolute(legacy_path)
	_check(str(SettingsStore.PREFS_DEFAULTS.get("city_sub_lang", "")) == "en",
			"偏好骨架：城市副标题语言默认英语")
	_check(bool(SettingsStore.PREFS_DEFAULTS.get("map_import_copy", false)),
			"偏好骨架：参考图导入默认复制进工程")
	var lock_pid := SettingsStore.editor_lock_pid()
	_check(lock_pid == 0 or OS.is_process_running(lock_pid), "编辑器锁读取安全（无残留或进程存活）")

	# —— 18. m3.10 标准语言预设与同类文字回退链 ——
	for code in ["ko", "de", "ru", "yue", "sr", "hi"]:
		_check(FileAccess.file_exists(SettingsStore.loc_path(code)),
				"预设地名 yaml 存在：%s" % code)
		_check(FileAccess.file_exists(SettingsStore.language_def_path(code)),
				"预设语言定义存在：%s（名字/字体，现实语言也可配字体）" % code)
	var ch: Array[String] = SettingsStore.fallback_chain("ko")
	_check(ch.size() == 4 and ch[0] == "ko" and ch[1] == "zh",
			"汉字类回退链：ko → zh 优先（实际 %s）" % ", ".join(ch))
	var cl: Array[String] = SettingsStore.fallback_chain("en")
	_check(cl.size() == 15 and cl[1] == "de" and cl[13] == "tr" and cl[14] == "zh",
			"拉丁类回退链按批复顺序 + zh 兜底（%d 项）" % cl.size())
	var cc: Array[String] = SettingsStore.fallback_chain("uk")
	_check(cc.size() == 4 and cc[1] == "ru", "西里尔类回退链：优先俄语")
	_check(SettingsStore.fallback_chain("xni").size() == 2, "自定义/虚构语言只回退 zh（不进类链）")
	_check(SettingsStore.city_display_name("myksolonia", "ko") == SettingsStore.city_display_name("myksolonia", "zh"),
			"汉字类留空被汉语替补（ko → %s）" % SettingsStore.city_display_name("myksolonia", "ko"))
	# 链上第一个非空值 = 查询结果（不预设具体译文：用户可能在编辑器里已填某些语言）
	var de_expect := ""
	for code in SettingsStore.fallback_chain("de"):
		de_expect = SettingsStore._loc_lookup("cities", "myksolonia", code)
		if not de_expect.is_empty():
			break
	_check(SettingsStore.city_display_name("myksolonia", "de") == de_expect and not de_expect.is_empty(),
			"拉丁类按链序取第一个非空值（de → %s）" % de_expect)
	_check(SettingsStore.world_display_name("Novera", "fr") == SettingsStore.world_display_name("Novera", "en"),
			"世界名走同类回退链（fr → %s）" % SettingsStore.world_display_name("Novera", "fr"))
	_check(SettingsStore.city_display_name("myksolonia", "hi") == SettingsStore.city_display_name("myksolonia", "zh"),
			"未归类语言（hi）回退 zh")

	# —— 19. m3.11 数据根（导出版数据外置）——
	_check(SettingsStore.data_root() == "res://", "开发环境数据根 = res://（实际 %s）" % SettingsStore.data_root())
	_check(SettingsStore.climate_dir().ends_with("/Climate") or SettingsStore.climate_dir().ends_with("\\Climate"),
			"气候目录挂在数据根下：%s" % SettingsStore.climate_dir())
	_check(SettingsStore.os_path("res://Worlds") != "res://Worlds", "os_path 把 res:// 翻译成真实路径")
	_check(SettingsStore.resolve_media_path("res://Maps/x.png").ends_with("Maps/x.png"),
			"res:// 媒体路径按数据根解析")
	_check(SettingsStore.resolve_media_path("D:/x.png") == "D:/x.png", "绝对路径原样返回")
	OS.set_environment("FF_DATA_DIR", "D:/ff_probe_data")
	_check(SettingsStore.data_root() == "D:/ff_probe_data", "FF_DATA_DIR 覆盖数据根")
	_check(SettingsStore.climate_dir() == "D:/ff_probe_data/Climate", "覆盖后的气候目录")
	OS.set_environment("FF_DATA_DIR", "")
	_check(SettingsStore.data_root() == "res://", "移除覆盖后恢复默认")
	_check(SettingsStore.data_writable(), "开发环境数据根可写")
	OS.set_environment("FF_DATA_DIR", "res://icon.svg/subdir")  # 路径穿过一个文件 → 写探针必败
	_check(not SettingsStore.data_writable(), "不可写的数据根能被检出（m3.12 批复）")
	OS.set_environment("FF_DATA_DIR", "")

	# —— 20. m3.13 .ffw 内容包（覆盖优先级；批复示例：同一城市不同的表达文本）——
	var test_root := "user://ff_selftest_data"
	DirAccess.make_dir_recursive_absolute(test_root)
	for old_pack in [test_root.path_join("ffmods/10_base.ffw"), test_root.path_join("ffmods/99_fix.ffw")]:
		if FileAccess.file_exists(old_pack):  # 上次自检残留：先清（mtime 变了会自然失效，防上次中途失败）
			DirAccess.remove_absolute(old_pack)
	OS.set_environment("FF_DATA_DIR", test_root)
	DirAccess.make_dir_recursive_absolute(SettingsStore.cities_dir())
	DirAccess.make_dir_recursive_absolute(SettingsStore.climate_dir())
	DirAccess.make_dir_recursive_absolute(SettingsStore.loc_dir())
	var ffdir := FfwPacks.dir()
	DirAccess.make_dir_recursive_absolute(SettingsStore.os_path(ffdir))
	# 基线：本体带的城市 aleksandrowicz（散文件口径）
	var csv := PackedStringArray()
	csv.append("tmean,5,6,7,8,9,10,11,12,13,14,15,16")
	csv.append("rmean,1,1,1,1,1,1,1,1,1,1,1,1")
	csv.append("thigh,7,8,9,10,11,12,13,14,15,16,17,18")
	csv.append("tlow,1,2,3,4,5,6,7,8,9,10,11,12")
	csv.append("raint,2,2,2,2,2,2,2,2,2,2,2,2")
	var csvw := FileAccess.open(SettingsStore.climate_dir().path_join("aleksandrowicz.csv"), FileAccess.WRITE)
	csvw.store_string("\n".join(csv))
	csvw.close()
	SettingsStore._save_json(SettingsStore.cities_dir().path_join("aleksandrowicz.json"),
			{"world": "provia", "anchor": "latlong"})
	SettingsStore._save_json(SettingsStore.worlds_dir().path_join("provia.json"), {"seed": "base-seed"})
	SettingsStore.save_localization_file(SettingsStore.loc_path("zh"),
			{"cities": {"aleksandrowicz": "Aleks"}, "worlds": {"provia": "普罗维亚"}})
	# 包 1（10_base.ffw）：同一城市的**另一种表达文本** + 新世界 + 包新增城市
	var p1 := ffdir.path_join("10_base.ffw")
	_check(_mk_ffw(p1, {
		"Localization/zh.yaml": "cities:\n  aleksandrowicz: 亚历山德罗维奇\n",
		"Worlds/provia.json": JSON.stringify({"seed": "from-pack-1"}),
		"Cities/newcity.json": JSON.stringify({"world": "provia"}),
		"Climate/newcity.csv": "\n".join(csv),
	}), "内容包 1 写盘")
	# 包 2（99_fix.ffw）：更高优先级，覆盖同一个世界文件
	var p2 := ffdir.path_join("99_fix.ffw")
	_check(_mk_ffw(p2, {"Worlds/provia.json": JSON.stringify({"seed": "from-pack-2"})}), "内容包 2 写盘")
	SettingsStore.invalidate_localization_cache()
	_check(FfwPacks.winner_for("Worlds/provia.json").ends_with("99_fix.ffw"),
			"文件名靠后的包优先（%s）" % FfwPacks.winner_for("Worlds/provia.json").get_file())
	_check(str(SettingsStore.load_world("provia").get("seed", "")) == "from-pack-2",
			"世界文件整文件覆盖：读包 2（实际 %s）" % str(SettingsStore.load_world("provia").get("seed", "")))
	_check(SettingsStore.city_display_name("aleksandrowicz") == "亚历山德罗维奇",
			"批复示例：包里的城市表达文本覆盖原文（实际 %s）" % SettingsStore.city_display_name("aleksandrowicz"))
	_check(SettingsStore.world_display_name("provia") == "普罗维亚",
			"键级合并：包没带的键保留基线（实际 %s）" % SettingsStore.world_display_name("provia"))
	_check(SettingsStore.list_world_ids().has("provia") and SettingsStore.list_city_ids().has("newcity"),
			"清单并集：包新增的城市/世界被列出")
	_check(SettingsStore.load_climate("newcity") != null
			and SettingsStore.load_climate("newcity").city_name == "newcity",
			"包新增城市的气候表可读（ClimateData.load_from_text）")
	_check(SettingsStore.load_climate("aleksandrowicz") != null
			and SettingsStore.load_climate("aleksandrowicz").month_value("rain_days", 3) == 2.0,
			"基线城市的气候表仍可读（包未覆盖 → 散文件）")
	_check(SettingsStore.list_languages().has("zh"), "语言清单在内容包环境下正常")
	OS.set_environment("FF_DATA_DIR", "")
	FfwPacks.invalidate()
	# 临时数据根清理（best-effort：文件逐个删，目录留待系统/下次覆盖）
	for rf in ["aleksandrowicz.csv", "newcity.csv"]:
		DirAccess.remove_absolute(test_root.path_join("Climate/" + rf))
	for rf in ["aleksandrowicz.json", "newcity.json"]:
		DirAccess.remove_absolute(test_root.path_join("Cities/" + rf))
	DirAccess.remove_absolute(test_root.path_join("Worlds/provia.json"))
	DirAccess.remove_absolute(test_root.path_join("Localization/zh.yaml"))
	DirAccess.remove_absolute(test_root.path_join("ffmods/10_base.ffw"))
	DirAccess.remove_absolute(test_root.path_join("ffmods/99_fix.ffw"))

	# —— 21. 0.0.2 批A：自定义历法引擎（新正历阴历 19 年表对账 + 阳历公历推算）——
	_run_calendar_section()
	# —— 22. 0.0.2 批B：CSV N 列泛化 + 引擎历法空间 + 气候列继承 ——
	_run_calendar_b_section()
	# —— 23. 批C 前置：绝对周期（星期/日柱）、远年锚定、日期格式模板 ——
	_run_cycles_section()
	# —— 24. 批C：节日系统（列表文件/城市多选并集/双历轨道比对）——
	_run_fest_section()
	# —— 25. 批D 前置：势力（模板/下发/成员与世界过滤）——
	_run_faction_section()
	# —— 26. 批D：重命名（引用同步——世界/城市/历法/节日列表/势力）——
	_run_rename_section()
	# —— 27. 批F：世界伪公历（气候基准/天数相差/绝对日种子）+ 节日条目重命名 + 资源索引 ——
	_run_pseudo_section()
	_run_batch_j_section()
	_run_batch_k_section()
	_run_phen_m1_section()
	_run_phen_m2_section()
	_run_phen_m3_section()
	_run_pen_u_section()
	_finish()


## 21. 新正历阴历 19 年表样本（aiTests/classic0.0.1/新正历_19年表_10226-10245.md 逐行转录）：
## [年, 公历正月初一, 年长, 闰日, 大闰, 十二个月长]。10245 应与 10226 循环重合（周期 19）。
const LUNAR_ROWS := [
	[10226, "2026-02-12", 356, 2, 0, [30, 29, 30, 29, 30, 29, 30, 29, 30, 29, 30, 29]],
	[10227, "2027-02-03", 358, 3, 0, [30, 29, 30, 29, 30, 30, 29, 30, 29, 30, 29, 30]],
	[10228, "2028-01-27", 379, 3, 22, [29, 30, 29, 30, 29, 30, 29, 30, 30, 29, 30, 29]],
	[10229, "2029-02-09", 356, 2, 0, [30, 29, 30, 29, 30, 29, 30, 29, 30, 29, 30, 29]],
	[10230, "2030-01-31", 358, 3, 0, [30, 30, 29, 30, 29, 30, 29, 30, 29, 30, 29, 30]],
	[10231, "2031-01-24", 378, 3, 21, [29, 30, 29, 30, 29, 30, 30, 29, 30, 29, 30, 29]],
	[10232, "2032-02-06", 359, 4, 0, [30, 29, 30, 29, 30, 29, 30, 29, 30, 30, 29, 30]],
	[10233, "2033-01-30", 380, 4, 22, [29, 30, 29, 30, 29, 30, 29, 30, 29, 30, 29, 30]],
	[10234, "2034-02-14", 356, 2, 0, [29, 30, 30, 29, 30, 29, 30, 29, 30, 29, 30, 29]],
	[10235, "2035-02-05", 358, 3, 0, [30, 29, 30, 29, 30, 29, 30, 30, 29, 30, 29, 30]],
	[10236, "2036-01-29", 378, 3, 21, [29, 30, 29, 30, 29, 30, 29, 30, 29, 30, 30, 29]],
	[10237, "2037-02-10", 356, 2, 0, [30, 29, 30, 29, 30, 29, 30, 29, 30, 29, 30, 29]],
	[10238, "2038-02-01", 358, 3, 0, [30, 29, 30, 30, 29, 30, 29, 30, 29, 30, 29, 30]],
	[10239, "2039-01-25", 379, 3, 22, [29, 30, 29, 30, 29, 30, 29, 30, 30, 29, 30, 29]],
	[10240, "2040-02-08", 359, 4, 0, [30, 29, 30, 29, 30, 29, 30, 29, 30, 29, 30, 30]],
	[10241, "2041-02-01", 379, 4, 21, [29, 30, 29, 30, 29, 30, 29, 30, 29, 30, 29, 30]],
	[10242, "2042-02-15", 356, 2, 0, [29, 30, 29, 30, 30, 29, 30, 29, 30, 29, 30, 29]],
	[10243, "2043-02-06", 358, 3, 0, [30, 29, 30, 29, 30, 29, 30, 29, 30, 30, 29, 30]],
	[10244, "2044-01-30", 379, 3, 22, [29, 30, 29, 30, 29, 30, 29, 30, 29, 30, 29, 30]],
	[10245, "2045-02-12", 356, 2, 0, [30, 29, 30, 29, 30, 29, 30, 29, 30, 29, 30, 29]],
]


func _run_calendar_section() -> void:
	# 21.1 阴历：19 行样本转置出数列 → 重建规则 → 对账全部 20 年（含 10245 循环回卷）
	var seqs: Array = []
	for c in 12:
		var s: Array = []
		for k in 19:
			s.append(int(LUNAR_ROWS[k][5][c]))
		seqs.append(s)
	var rd: Array = []
	var dr: Array = []
	for k in 19:
		rd.append(int(LUNAR_ROWS[k][3]))
		dr.append(int(LUNAR_ROWS[k][4]))
	var months: Array = []
	for c in 12:
		months.append({"id": "m%d" % (c + 1), "days": {"seq": seqs[c], "from": 10226}})
	var lunar := CalendarRules.normalize({
		"anchor": {"y": 10226, "m": 1, "d": 1, "g": {"y": 2026, "m": 2, "d": 12}},
		"months": months,
		"inserts": [
			{"after": "m6", "id": "runri", "when": "1", "days": {"seq": rd, "from": 10226}},
			{"after": "runri", "id": "darun", "when": "1", "days": {"seq": dr, "from": 10226}},
		],
	})
	_check(not lunar.is_empty(), "阴历规则合法")
	if lunar.is_empty():
		return
	_check(CalendarRules.date_to_day(lunar, 10226, 1, 1) == 0, "锚日 = 0 天")
	var total := 0
	for row in LUNAR_ROWS:
		var y: int = row[0]
		var base: Array = []
		var rdv := -1
		var drv := -1
		for e in CalendarRules.layout(lunar, y):
			if e.insert:
				if e.id == "runri":
					rdv = e.days
				elif e.id == "darun":
					drv = e.days
			else:
				base.append(e.days)
		_check(base == row[5], "%d 年十二个月长逐一对上" % y)
		_check(rdv == int(row[3]), "%d 年闰日 = %d" % [y, row[3]])
		_check(drv == int(row[4]), "%d 年大闰 = %d" % [y, row[4]])
		_check(CalendarRules.days_in_year(lunar, y) == int(row[2]), "%d 年长 = %d" % [y, row[2]])
		total += int(row[2])
	_check(total == 7296, "20 年合计 7296 天（实际 %d）" % total)
	# 公历锚定：逐年正月初一 ↔ 公历日期
	var au := CalendarRules.anchor_unix(lunar)
	_check(au == Time.get_unix_time_from_datetime_dict({
		"year": 2026, "month": 2, "day": 12, "hour": 0, "minute": 0, "second": 0,
	}), "锚日公历 = 2026-02-12")
	var cum := 0
	for row in LUNAR_ROWS:
		var g := _parse_greg(str(row[1]))
		var want := Time.get_unix_time_from_datetime_dict({
			"year": g.x, "month": g.y, "day": g.z, "hour": 0, "minute": 0, "second": 0,
		})
		_check(CalendarRules.unix_from_day(lunar, cum) == want,
				"%d 年正月初一 ↔ 公历 %s" % [row[0], row[1]])
		cum += int(row[2])
	# 逐日往返（含闰日/大闰日）
	var rt_fail := 0
	var dn_m6end := CalendarRules.date_to_day(lunar, 10228, 6, 30)
	var dn_runri := CalendarRules.date_to_day_id(lunar, 10228, "runri", 1)
	var dn_darun := CalendarRules.date_to_day_id(lunar, 10228, "darun", 1)
	_check(dn_runri == dn_m6end + 1, "10228 闰日紧接六月末")
	_check(dn_darun == dn_runri + 3, "10228 大闰紧接闰日（闰 3 天）")
	for row in LUNAR_ROWS:
		var y: int = row[0]
		for mi in 12:
			var md: int = int(row[5][mi])
			for d in range(1, md + 1):
				var dn := CalendarRules.date_to_day(lunar, y, mi + 1, d)
				var back := CalendarRules.day_to_date(lunar, dn)
				if dn < 0 or back.is_empty() or back.y != y or back.mi != mi + 1 or back.d != d:
					rt_fail += 1
		for d in range(1, int(row[3]) + 1):
			var dn := CalendarRules.date_to_day_id(lunar, y, "runri", d)
			var back := CalendarRules.day_to_date(lunar, dn)
			if dn < 0 or back.is_empty() or back.id != "runri" or back.d != d:
				rt_fail += 1
		for d in range(1, int(row[4]) + 1):
			var dn := CalendarRules.date_to_day_id(lunar, y, "darun", d)
			var back := CalendarRules.day_to_date(lunar, dn)
			if dn < 0 or back.is_empty() or back.id != "darun" or back.d != d:
				rt_fail += 1
	_check(rt_fail == 0, "7296 天逐日往返（失败 %d）" % rt_fail)
	# 循环周期（批复 5）：10245 ≡ 10226、10225 ≡ 10244（mod 19，含 from 之前回卷）
	_check(CalendarRules.layout(lunar, 10245) == CalendarRules.layout(lunar, 10226),
			"10245 与 10226 循环重合")
	_check(CalendarRules.layout(lunar, 10225) == CalendarRules.layout(lunar, 10244),
			"10225 回卷等于 10244")
	# 星期顺推
	_check(CalendarRules.weekday_of(lunar, 0) == _sakamoto_local(2026, 2, 12), "锚日星期 = 公历星期")
	_check(CalendarRules.weekday_of(lunar, 1) == _sakamoto_local(2026, 2, 13), "星期顺推一天")

	# 21.2 阳历：从公历推算（批复 4）。锚 10226-1-1 = 2026-02-04（立春）。
	# 甲案月长（待用户终裁，自检按实际锚点矩阵断言）：除炎月 31平/32闰（明文法度）外
	# 全部固定 [30,30,31,31,31,M6,31,30,30,30,30,30]。锚点命中实测：闰年 12/12 全中
	# （立秋 8/8 正是文本双值之一）；平年 m7..m12 起日整体 −1（8/7, 9/7 …），在节气
	# ±1 漂移范围内。乙案（文本差分）平年 12/12 但闰年出「6月33日」违反明文法度；
	# 丙案（DeepSeek 折中）平年 12/12 但闰年 7/12 且引入无文本依据的 32 天伏月。
	var leap_expr := ("31 + int((posmod(gy, 4) == 0 and posmod(gy, 100) != 0)"
			+ " or posmod(gy, 400) == 0)")
	# 月份 id 与阴历同为 m1..m12：阴历阳历同名（批复）——months.<id> 一个命名空间两历共用
	var solar := CalendarRules.normalize({
		"anchor": {"y": 10226, "m": 1, "d": 1, "g": {"y": 2026, "m": 2, "d": 4}},
		"months": [
			{"id": "m1", "days": 30}, {"id": "m2", "days": 30}, {"id": "m3", "days": 31},
			{"id": "m4", "days": 31}, {"id": "m5", "days": 31},
			{"id": "m6", "days": {"expr": leap_expr}},
			{"id": "m7", "days": 31}, {"id": "m8", "days": 30}, {"id": "m9", "days": 30},
			{"id": "m10", "days": 30}, {"id": "m11", "days": 30}, {"id": "m12", "days": 30},
		],
	})
	_check(not solar.is_empty(), "阳历规则合法")
	if solar.is_empty():
		return
	var solar_fixed: Array = [30, 30, 31, 31, 31, 31, 31, 30, 30, 30, 30, 30]
	var solar_base: Array = []
	for e in CalendarRules.active_months(solar, 10227):
		solar_base.append(e.days)
	_check(solar_base == solar_fixed, "阳历平年月长表（甲案：仅炎月随闰变化）")
	_check(CalendarRules.days_in_year(solar, 10227) == 365, "阳历平年 365 天")
	_check(CalendarRules.days_in_year(solar, 10228) == 366, "阳历 10228 闰 366 天")
	_check(CalendarRules.days_in_year(solar, 10200) == 366, "阳历 gy=2000 闰（%400，gy 变量）")
	_check(CalendarRules.days_in_year(solar, 10300) == 365, "阳历 gy=2100 不闰（%100）")
	_check(CalendarRules.date_to_day(solar, 10228, 6, 32) >= 0, "10228 有 6月32日")
	_check(CalendarRules.date_to_day(solar, 10227, 6, 32) == -1, "平年无 6月32日")
	var ny := Time.get_datetime_dict_from_unix_time(CalendarRules.unix_from_day(solar, 365))
	_check(ny.year == 2027 and ny.month == 2 and ny.day == 4, "10227-1-1 = 2027-02-04 立春")
	# 锚点矩阵（实测）：平年 = 中位表但 m7..m12 起日 −1；闰年因真实 2/29 落在年月内，
	# m2..m12 再 −1（惊蛰 3/5、清明 4/4——正是真实 2028 年的节气位置），炎月 +1 在月内抵消。
	# 锚表为「节气中位数」换算表（±1 属设计内漂移；立秋 8.8/8.9 双值即这种漂移的记录）。
	var anchors_leap: Array = [[2, 4], [3, 5], [4, 4], [5, 5], [6, 5], [7, 6], [8, 7], [9, 7], [10, 7], [11, 6], [12, 6], [1, 5]]
	var anchors_common: Array = [[2, 4], [3, 6], [4, 5], [5, 6], [6, 6], [7, 7], [8, 7], [9, 7], [10, 7], [11, 6], [12, 6], [1, 5]]
	var ddm := {}
	var a_fail := 0
	for mi in 12:
		ddm = Time.get_datetime_dict_from_unix_time(CalendarRules.unix_from_day(
				solar, CalendarRules.date_to_day(solar, 10228, mi + 1, 1)))
		if ddm.month != int(anchors_leap[mi][0]) or ddm.day != int(anchors_leap[mi][1]):
			a_fail += 1
	_check(a_fail == 0, "10228（闰年）月 1 日锚点 12/12（偏差 %d）" % a_fail)
	a_fail = 0
	for mi in 12:
		ddm = Time.get_datetime_dict_from_unix_time(CalendarRules.unix_from_day(
				solar, CalendarRules.date_to_day(solar, 10227, mi + 1, 1)))
		if ddm.month != int(anchors_common[mi][0]) or ddm.day != int(anchors_common[mi][1]):
			a_fail += 1
	_check(a_fail == 0, "10227（平年）立秋起 −1 漂移矩阵（偏差 %d）" % a_fail)
	# 21.2b 年长缓存与周期均值（批B 性能订正）：重复求值与缓存路径一致
	_check(CalendarRules.days_in_year(lunar, 10230) == 358, "年长缓存路径一致（10230）")
	_check(CalendarRules.days_in_year(lunar, 10231) == 378, "年长缓存路径一致（10231）")

	# 21.3 错误防御：拒绝非法规则；表达式失败/when 假 → 缺席，不崩、不随机
	_check(CalendarRules.normalize({}).is_empty(), "空规则拒绝")
	_check(CalendarRules.normalize("x").is_empty(), "非对象拒绝")
	_check(CalendarRules.normalize({
		"anchor": {"y": 1, "m": 1, "d": 1},
		"months": [{"id": "a", "days": 30}, {"id": "a", "days": 30}],
	}).is_empty(), "重复 id 拒绝")
	_check(CalendarRules.normalize({
		"anchor": {"y": 1, "m": 1, "d": 1},
		"months": [{"id": "a", "days": {"seq": [30]}}],
	}).is_empty(), "seq 缺 from 拒绝（批复 2）")
	_check(CalendarRules.normalize({
		"anchor": {"y": 1, "m": 1, "d": 1},
		"months": [{"id": "a", "days": {"expr": "a +"}}],
	}).is_empty(), "表达式解析失败拒绝")
	var bad_run := CalendarRules.normalize({
		"anchor": {"y": 1, "m": 1, "d": 1},
		"months": [{"id": "a", "days": 30}, {"id": "b", "days": {"expr": "1 / 0"}}],
	})
	_check(not bad_run.is_empty()
			and CalendarRules.days_in_year(bad_run, 1) == 30
			and CalendarRules.date_to_day(bad_run, 1, 2, 1) == -1,
			"表达式运行失败 → 0 天（缺席，确定性兜底）")
	var when_off := CalendarRules.normalize({
		"anchor": {"y": 1, "m": 1, "d": 1},
		"months": [{"id": "a", "days": 30}],
		"inserts": [{"after": "a", "id": "b", "when": "0", "days": 5}],
	})
	_check(not when_off.is_empty() and CalendarRules.days_in_year(when_off, 1) == 30,
			"when=0 插入月缺席")
	# 非整年锚日：锚在年中时，锚日仍为 0 天、向前可数到锚年前一年
	var mid := CalendarRules.normalize({
		"anchor": {"y": 5, "m": 2, "d": 10},
		"months": [{"id": "a", "days": 30}, {"id": "b", "days": 30}],
	})
	_check(not mid.is_empty() and CalendarRules.date_to_day(mid, 5, 2, 10) == 0,
			"年中锚日 = 0 天")
	var back1 := CalendarRules.day_to_date(mid, -1)
	_check(back1.y == 5 and back1.mi == 2 and back1.d == 9, "锚日前一天 = 5年2月9日")
	var back40 := CalendarRules.day_to_date(mid, -40)
	_check(back40.y == 4 and back40.mi == 2 and back40.d == 30, "跨年向前 = 4年2月30日")


## 解析 "YYYY-MM-DD" → {x=年, y=月, z=日}。
func _parse_greg(s: String) -> Dictionary:
	var p := s.split("-")
	return {"x": int(p[0]), "y": int(p[1]), "z": int(p[2])}


## 22. 批B：N 列 CSV（列数动态识别）+ 引擎历法空间（月长/插入月/气候列）+ rules 解析。
func _run_calendar_b_section() -> void:
	# 22.1 N 列 CSV
	var cd5 := ClimateData.load_from_text(
		"tmean,10,20,30,40,50\nthigh,15,25,35,45,55\ntlow,5,15,25,35,45\nraint,1,2,3,4,5\nsunlight_h,6,7,8,9,10\nhumidity,70,60,50,40,30\n", "n5")
	_check(cd5 != null, "5 列 CSV 解析")
	if cd5 != null:
		_check(cd5.months_count() == 5, "months_count = 5（实际 %d）" % cd5.months_count())
		_check(not is_nan(cd5.month_value("mean_temp", 5)), "第 5 月可取")
		_check(is_nan(cd5.month_value("mean_temp", 6)), "越界月返回 NAN")
	var cd13 := ClimateData.load_from_text(
		"月份,1,2,3,4,5,6,7,8,9,10,11,12,13\ntmean,0,1,2,3,4,5,6,7,8,9,10,11,12\n", "n13")
	_check(cd13 != null and cd13.months_count() == 13, "13 列 CSV：13 个月表头自动跳过")
	if cd13 != null:
		_check(is_equal_approx(cd13.month_value("mean_temp", 13), 12.0), "13 列第 13 月取值")
	var cd4 := ClimateData.load_from_text("1,2,3,4,tmean,注释\n5,6,7,8,raint,\n", "n4")
	_check(cd4 != null and cd4.months_count() == 4, "键在末列 N=4（注释列截断数值段）")
	# 22.2 引擎历法空间：4 个月 + 闰 3 天插入月（气候列继承 after=m2，批复 1）
	var rules4 := CalendarRules.normalize({
		"anchor": {"y": 1, "m": 1, "d": 1, "g": {"y": 2000, "m": 1, "d": 1}},
		"months": [
			{"id": "m1", "days": 30}, {"id": "m2", "days": 30},
			{"id": "m3", "days": 30}, {"id": "m4", "days": 5},
		],
		"inserts": [{"after": "m2", "id": "r1", "when": "1", "days": 3}],
	})
	_check(not rules4.is_empty(), "4 月+插入月规则合法")
	_check(CalendarRules.climate_column(rules4, "r1") == 2, "插入月气候列继承 after（m2）")
	var eng := WeatherEngine.new(cd5, "calworld", {}, {}, {"part": rules4})
	if eng == null:
		_finish()
		return
	var rep_a := eng.day_report(3, 2, 12)
	var rep_b := eng.day_report(3, 2, 12)
	_check(rep_a["high"] == rep_b["high"] and rep_a["low"] == rep_b["low"],
			"历法空间逐日确定性（同日两次生成一致）")
	var rep_i := eng.day_report(3, 2, 1, "r1")
	_check(is_finite(rep_i["high"]) and is_finite(rep_i["low"]), "插入月第 1 天生成")
	var rep_i3 := eng.day_report(3, 2, 3, "r1")
	_check(rep_i3["high"] != rep_i["high"] or rep_i3["low"] != rep_i["low"],
			"插入月内逐日互异")
	_check(eng.day_report(3, 2, 4, "r1")["high"] == rep_i3["high"],
			"插入月越界日钳到末日")
	var mr := eng.month_report(3, 2, "r1")
	_check(int(mr["days"]) == 3, "插入月月长 = 3 天（实际 %d）" % int(mr["days"]))
	_check(float(mr["rain_prob"]) >= 0.0 and float(mr["rain_prob"]) <= 1.0, "雨日占比合法")
	var rep_m4 := eng.day_report(3, 4, 5)
	_check(is_finite(rep_m4["high"]), "末月（5 天）末日生成")
	# 闰日紧邻 m2 → 温度在 m2 列（25）邻域（blend 继承）；宽松界防噪声抖动
	_check(absf(float(rep_i["high"]) - 25.0) < 20.0, "插入月温度在 after 列邻域")
	# 22.3 rules 解析入口
	var world := {"base_dates": [
		{"id": "g", "offset_days": 5},
		{"id": "x", "offset_days": 0, "rules": {
			"anchor": {"y": 1, "m": 1, "d": 1},
			"months": [{"id": "a", "days": 30}],
		}},
	]}
	_check(not SettingsStore.resolve_calendar_rules(world, "x").is_empty(), "resolve：rules 条目")
	_check(SettingsStore.resolve_calendar_rules(world, "g").is_empty(), "resolve：公历条目无 rules")
	_check(SettingsStore.resolve_calendar_rules(world, "zz").is_empty(), "resolve：未知 id")


## 23. 批C 前置批复：星期/日柱这类绝对锚定换算从时间戳直接取模、不经历法锚定；
## 锚日可锚很远的日期（只是矫正系数）；日期格式偏好模板。
func _run_cycles_section() -> void:
	# 23.1 日柱：1949-10-01 甲子日校准；2000-01-01 戊午；逐日 +1 (mod 60)
	var gz1: Dictionary = AbsoluteCycles.ganzhi_from_unix(
			AbsoluteCycles.days_from_civil(1949, 10, 1) * 86400)
	_check(str(gz1["name"]) == "甲子", "日柱校准：1949-10-01 = 甲子")
	var gz2: Dictionary = AbsoluteCycles.ganzhi_from_unix(
			AbsoluteCycles.days_from_civil(2000, 1, 1) * 86400)
	_check(str(gz2["name"]) == "戊午", "日柱：2000-01-01 = 戊午")
	var i1 := int(AbsoluteCycles.ganzhi_from_days(100)["index"])
	var i2 := int(AbsoluteCycles.ganzhi_from_days(101)["index"])
	_check((i2 - i1 + 60) % 60 == 1, "日柱逐日推进 (mod 60)")
	# 23.2 星期：时间戳直取 = Sakamoto（0=周日）
	var wd := AbsoluteCycles.weekday_from_unix(AbsoluteCycles.days_from_civil(2026, 11, 30) * 86400)
	_check(wd == _sakamoto_local(2026, 11, 30), "星期时间戳直取 = Sakamoto")
	# 23.3 days_from_civil 与 Time 对账（含闰/平/千年边界）
	var dfc_fail := 0
	for probe in [[1970, 1, 1], [2, 3, 1], [2000, 2, 29], [1900, 3, 1], [2026, 2, 12], [9999, 12, 31], [2028, 12, 31]]:
		var a := AbsoluteCycles.days_from_civil(int(probe[0]), int(probe[1]), int(probe[2])) * 86400
		var b := Time.get_unix_time_from_datetime_dict({
			"year": int(probe[0]), "month": int(probe[1]), "day": int(probe[2]),
			"hour": 0, "minute": 0, "second": 0,
		})
		if a != b:
			dfc_fail += 1
	_check(dfc_fail == 0, "days_from_civil 与 Time 对账 7 点（失败 %d）" % dfc_fail)
	# 23.4 远年锚定：世元 6480 与负年（锚日不设年份上限）
	var far := CalendarRules.normalize({
		"anchor": {"y": 6480, "m": 1, "d": 1, "g": {"y": 6480, "m": 1, "d": 1}},
		"months": [{"id": "a", "days": 30}, {"id": "b", "days": 30}],
	})
	_check(not far.is_empty(), "世元 6480 锚定合法")
	_check(CalendarRules.date_to_day(far, 6481, 1, 1) == 60, "6481-1-1 = 锚后 60 天")
	var neg := CalendarRules.normalize({
		"anchor": {"y": -1000, "m": 2, "d": 15, "g": {"y": -1000, "m": 6, "d": 15}},
		"months": [{"id": "a", "days": 30}, {"id": "b", "days": 30}],
	})
	_check(not neg.is_empty() and CalendarRules.date_to_day(neg, -1000, 2, 15) == 0,
			"负年锚日合法且为 0 天")
	# 23.5 日期格式模板渲染
	var s := AbsoluteCycles.format_date("{y}年{name}{d}日 {wd}", 10226, 10, 24, "10月", "周一", "戊申")
	_check(s == "10226年10月24日 周一", "模板渲染缺省口径")
	_check(AbsoluteCycles.format_date("{y}-{mm}-{dd} {gz}", 10226, 3, 7, "", "", "甲子")
			== "10226-03-07 甲子", "双零补位 + 日柱占位")
	_check(AbsoluteCycles.format_date("{未知} {m}", 1, 2, 3, "", "", "") == "{未知} 2",
			"未知占位符原样保留")
	_check(str(SettingsStore.PREFS_DEFAULTS.get("date_format", "")) != "", "偏好含 date_format 默认")


## 24. 节日系统数据层（临时数据根，用后即删）：列表读写/形状防御/城市多选并集/轨道比对。
func _run_fest_section() -> void:
	var root := "user://ff_selftest_fest"
	OS.set_environment("FF_DATA_DIR", ProjectSettings.globalize_path(root))
	DirAccess.make_dir_recursive_absolute(SettingsStore.worlds_dir())
	_check(SettingsStore.save_world_festivals("festworld", {"lists": "x"}) == ERR_INVALID_DATA,
			"节日文件形状防御（lists 非字典拒绝）")
	var lists := {
		"common": [
			{"id": "shuinian", "cal": "tai", "mid": "m4", "d": 15},
			{"id": "xinnian", "cal": "yang", "mid": "m1", "d": 1},
			{"id": "runrije", "cal": "tai", "mid": "runri", "d": 2},
		],
		"west_local": [{"id": "furi_west", "cal": "tai", "mid": "m6", "d": 1}],
	}
	_check(SettingsStore.save_world_festivals("festworld", {"lists": lists}) == OK, "节日列表写入")
	SettingsStore.save_world("festworld", {"seed": 1, "base_times": [], "base_dates": [
		{"id": "tai", "offset_days": 0}, {"id": "yang", "offset_days": 0}]})
	_check(SettingsStore.list_world_ids().has("festworld"), "世界清单不含 .festivals.json 且能读到世界")
	_check(not SettingsStore.list_world_ids().has("festworld.festivals"), "附属文件不冒充世界")
	# 城市多选分配：主历 tai + 副历 yang，挂两个列表 → 并集 3 条
	var city_a := {"world": "festworld", "calendar": "tai", "calendar_alt": "yang",
			"festivals": ["common", "west_local"]}
	_check(SettingsStore.festivals_for_city(city_a).size() == 4, "双列表并集 4 条（common 3 + west_local 1）")
	# 只挂主历的城市：common 里 yang 轨的节日不适用（不挂该历法就不庆祝）
	var city_b := {"world": "festworld", "calendar": "tai", "calendar_alt": "", "festivals": ["common"]}
	var got := SettingsStore.festivals_for_city(city_b)
	_check(got.size() == 2, "未挂 yang 历法的城市剔除其节日（剩 2 条）")
	var names := SettingsStore.festival_names_for_track(city_b, "tai", {"id": "m4", "d": 15}, "zh")
	_check(names == ["shuinian"], "主历轨道节日命中（缺译文回退 id）")
	_check(SettingsStore.festival_names_for_track(city_b, "yang", {"id": "m1", "d": 1}, "zh").is_empty(),
			"另一轨道不串场")
	var names_run := SettingsStore.festival_names_for_track(city_a, "tai", {"id": "runri", "d": 2}, "zh")
	_check(names_run == ["runrije"], "闰日也能设节（mid = 插入月 id）")
	var city_dup := {"world": "festworld", "calendar": "tai", "calendar_alt": "",
			"festivals": ["common", "west_local", "common"]}
	_check(SettingsStore.festivals_for_city(city_dup).size() == 3, "重复列表去重（先到先得）")
	# 清理：恢复数据根指向开发目录
	OS.set_environment("FF_DATA_DIR", "")
	DirAccess.remove_absolute(root.path_join("Worlds/festworld.json"))
	DirAccess.remove_absolute(root.path_join("Worlds/festworld.festivals.json"))
	DirAccess.remove_absolute(root.path_join("Worlds"))
	DirAccess.remove_absolute(root)


## 独立 Sakamoto（不引用被测模块）：0=周日 … 6=周六。
func _sakamoto_local(year: int, month: int, day: int) -> int:
	const T := [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4]
	var y := year - (1 if month < 3 else 0)
	@warning_ignore("integer_division")
	return posmod(y + y / 4 - y / 100 + y / 400 + T[month - 1] + day, 7)


## 自检用：写一个最小 .ffw（zip；user:// 与真实路径都先转 OS 路径）。
static func _mk_ffw(path: String, files: Dictionary) -> bool:
	var zp := ZIPPacker.new()
	if zp.open(SettingsStore.os_path(path)) != OK:
		return false
	for rel in files:
		zp.start_file(str(rel))
		zp.write_file(str(files[rel]).to_utf8_buffer())
		zp.close_file()
	zp.close()
	return true


func _check_day(cd: ClimateData, date: Dictionary, rep: Dictionary) -> void:
	var key := "%04d-%02d-%02d" % [date.year, date.month, date.day]
	_check(is_finite(rep["high"]) and is_finite(rep["low"]), "温度为有限值 @%s" % key)
	_check(rep["low"] < rep["high"], "低温 < 高温 @%s" % key)
	_check(rep["rain_prob"] >= 0.0 and rep["rain_prob"] <= 1.0,
			"降雨可能为当月雨日占比 0..1 @%s" % key)
	# 记录钳制用的是跨月加权后的记录，因此断言取当月与两侧邻月记录的较宽界
	var m: int = date.month
	var rh: float = maxf(cd.month_value("record_high", m),
			maxf(cd.month_value("record_high", _adj_month(m, -1)),
					cd.month_value("record_high", _adj_month(m, 1))))
	var rl: float = minf(cd.month_value("record_low", m),
			minf(cd.month_value("record_low", _adj_month(m, -1)),
					cd.month_value("record_low", _adj_month(m, 1))))
	_check(rep["high"] <= rh + 1e-6, "高温 ≤ 当月及邻月记录上限 @%s" % key)
	_check(rep["low"] >= rl - 1e-6, "低温 ≥ 当月及邻月记录下限 @%s" % key)


func _adj_month(month: int, delta: int) -> int:
	return (month - 1 + delta + 12) % 12 + 1


func _check(cond: bool, msg: String) -> void:
	if not cond:
		_fails += 1
		printerr("[FAIL] " + msg)


## 批U：锚模型（贝塞尔控制柄）——d↔锚往返、发射确定性、引擎采样兼容、行进弧长插值。
func _run_pen_u_section() -> void:
	var a1: Dictionary = WeatherEngine._parse_anchors("M 0.5,0.5 L 0.6,0.4 L 0.7,0.6")
	_check((a1["anchors"] as Array).size() == 3 and not bool(a1["closed"]), "折线读入 3 角点")
	var d1: String = WeatherEngine._d_from_anchors(a1["anchors"], false, "%.4f")
	_check(d1 == "M 0.5000,0.5000 L 0.6000,0.4000 L 0.7000,0.6000", "角点发射原样（%s）" % d1)
	var a2: Dictionary = WeatherEngine._parse_anchors(
			"M 0.1,0.1 C 0.2,0.1 0.3,0.2 0.4,0.2 L 0.5,0.5 Z")
	var anch2: Array = a2["anchors"]
	_check(anch2.size() == 3 and bool(a2["closed"]), "C 段读入 3 锚+闭合")
	_check((anch2[0]["h_out"] as Vector2).is_equal_approx(Vector2(0.1, 0.0)), "c1 → 首锚 h_out")
	_check((anch2[1]["h_in"] as Vector2).is_equal_approx(Vector2(-0.1, 0.0)), "c2 → 次锚 h_in")
	var d2a: String = WeatherEngine._d_from_anchors(anch2, true, "%.4f")
	_check(d2a == WeatherEngine._d_from_anchors(anch2, true, "%.4f"), "发射确定性（两次逐字节一致）")
	var back: Dictionary = WeatherEngine._parse_anchors(d2a)
	var back_a: Array = back["anchors"]
	_check(back_a.size() == 3 and bool(back["closed"]), "发射→读回往返")
	# 批Z 闭环：声明了空路线的现象 = 零覆盖（与无现象基线逐位一致）；无路线驻留现象不受影响
	var cdx := ClimateData.load_from_text(
		"tmean,10,10,10,10\nthigh,12,12,12,12\ntlow,8,8,8,8\nrmean,3,3,3,3\nraint,2,2,2,2\nsnowt,0,0,0,0\nsunlight_h,8,8,8,8\nhumidity,60,60,60,60\n", "pwz")
	var rulesz := CalendarRules.normalize({"anchor": {"y": 1, "m": 1, "d": 1, "g": {"y": 2000, "m": 1, "d": 1}},
			"months": [{"id": "m1", "days": 30}, {"id": "m2", "days": 30},
				{"id": "m3", "days": 30}, {"id": "m4", "days": 30}]})
	var wz := {"seed": "", "monthly_total_strength": 0.0,
			"map": {"lat_top": 10.0, "lat_bottom": 0.0, "lon_span": 40.0, "center_long": 20.0}}
	var cityz := {"lati": 2.0, "long": 20.0, "climate_stability": 1.0}
	var phenz := [{"id": "ep", "origin": {"p_per_day": 0.5, "lat_min": 0.0, "lat_max": 5.0, "season": [1, 12]},
			"duration_hours": [48.0, 48.0], "shape": {"type": "ellipse", "axes_km": [4000.0, 4000.0]},
			"rules": {"temp_high": 5.0, "temp_low": 5.0, "cloud": 0.0, "rain_bias": 0.0},
			"life": {"attack": 12, "decay": 12, "sustain": 154, "release": 12},
			"routes": [{"d": "", "weight": 1.0, "ann": []}]}]
	var framez := {"part": rulesz, "anchor_rules": rulesz, "phenomena": phenz, "match_ok": true}
	var framez0 := {"part": rulesz, "anchor_rules": rulesz, "phenomena": [], "match_ok": true}
	var e_empty := WeatherEngine.new(cdx, "pwz", wz, cityz, framez)
	var e_none := WeatherEngine.new(cdx, "pwz", wz, cityz, framez0)
	var mr1: Dictionary = e_empty.month_report(120, 3)
	var mr2: Dictionary = e_none.month_report(120, 3)
	var s1 := 0.0
	for de in mr1.day_entries:
		s1 += float(de.high)
	var s2 := 0.0
	for de in mr2.day_entries:
		s2 += float(de.high)
	_check(absf(s1 - s2) < 0.01,
			"空路线现象=零覆盖（月均高温与无现象基线一致 %.3f vs %.3f）" % [s1, s2])
	_check((back_a[1]["pos"] as Vector2).is_equal_approx(anch2[1]["pos"] as Vector2)
			and (back_a[1]["h_in"] as Vector2).is_equal_approx(anch2[1]["h_in"] as Vector2),
			"往返保柄（位置与 h_in 不漂移）")
	var rv: Dictionary = WeatherEngine._parse_route_verts("M 0.1,0.1 C 0.2,0.1 0.3,0.2 0.4,0.2")
	var verts: PackedVector2Array = rv["verts"]
	_check(verts.size() == 2 and (verts[1] as Vector2).is_equal_approx(Vector2(0.4, 0.2)),
			"引擎 C 路线 verts=锚位（控制点不入顶点）")
	var segs: Array = rv["segs"]
	_check(segs.size() == 1 and (segs[0] as PackedVector2Array).size() == 9, "引擎 C 段 8 采样（9 点）")


func _finish() -> void:
	if _fails == 0:
		print("== 全部通过 ==")
	else:
		printerr("== %d 项失败 ==" % _fails)
	quit(1 if _fails > 0 else 0)


## 25. 势力（临时数据根，用后即删）：模板落盘/形状防御/下发写成员城市/世界与成员过滤。
func _run_faction_section() -> void:
	var root := "user://ff_selftest_fac"
	OS.set_environment("FF_DATA_DIR", ProjectSettings.globalize_path(root))
	DirAccess.make_dir_recursive_absolute(SettingsStore.worlds_dir())
	DirAccess.make_dir_recursive_absolute(SettingsStore.cities_dir())
	_check(SettingsStore.save_world_factions("facworld", {"factions": []}) == ERR_INVALID_DATA,
			"势力文件形状防御（factions 非字典拒绝）")
	SettingsStore.save_world("facworld", {"seed": 1, "base_times": [], "base_dates": [
		{"id": "cx", "offset_days": 0}, {"id": "cy", "offset_days": 0}]})
	DirAccess.make_dir_recursive_absolute(SettingsStore.climate_dir())
	for cid in ["ca", "cb", "c_other"]:
		var cf := FileAccess.open(SettingsStore.climate_dir().path_join(cid + ".csv"), FileAccess.WRITE)
		cf.store_string("tmean,10,10,10,10,10,10,10,10,10,10,10,10
")
		cf.close()
	var fac := {"factions": {"gui": {"cities": ["ca", "c_other"], "calendar": "cx",
			"calendar_alt": "cy", "festivals": ["fl"]}}}
	_check(SettingsStore.save_world_factions("facworld", fac) == OK, "势力模板写入")
	# 成员城市 ca（本世界）；cb 本世界但不在成员里；c_other 挂在别的世界（会被过滤）
	SettingsStore.save_city("ca", {"world": "facworld", "calendar": "", "calendar_alt": "", "festivals": []})
	SettingsStore.save_city("cb", {"world": "facworld", "calendar": "", "calendar_alt": "", "festivals": []})
	SettingsStore.save_city("c_other", {"world": "otherworld", "calendar": "", "calendar_alt": "", "festivals": []})
	var n := SettingsStore.apply_faction("facworld", "gui")
	_check(n == 1, "下发只作用于本世界成员城市（实际 %d，应为 1）" % n)
	var ca := SettingsStore.load_city("ca")
	_check(str(ca.get("calendar", "")) == "cx" and str(ca.get("calendar_alt", "")) == "cy"
			and (ca.get("festivals", []) as Array) == ["fl"], "成员城市收到完整分配")
	var cb := SettingsStore.load_city("cb")
	_check(str(cb.get("calendar", "")) == "", "非成员城市不受影响")
	_check(SettingsStore.apply_faction("facworld", "nope") == -1, "未知势力返回 -1")
	# 清理
	OS.set_environment("FF_DATA_DIR", "")
	for f in ["facworld.json", "facworld.factions.json"]:
		DirAccess.remove_absolute(root.path_join("Worlds").path_join(f))
	for f in ["ca.json", "cb.json", "c_other.json"]:
		DirAccess.remove_absolute(root.path_join("Cities").path_join(f))
	for f in ["ca.csv", "cb.csv", "c_other.csv"]:
		DirAccess.remove_absolute(root.path_join("Climate").path_join(f))
	DirAccess.remove_absolute(root.path_join("Worlds"))
	DirAccess.remove_absolute(root.path_join("Cities"))
	DirAccess.remove_absolute(root.path_join("Climate"))
	DirAccess.remove_absolute(root)


## 26. 重命名引用同步（临时数据根，用后即删）：五类实体的引用者一起改；冲突与未知拒绝。
func _run_rename_section() -> void:
	var root := "user://ff_selftest_rename"
	OS.set_environment("FF_DATA_DIR", ProjectSettings.globalize_path(root))
	DirAccess.make_dir_recursive_absolute(SettingsStore.worlds_dir())
	DirAccess.make_dir_recursive_absolute(SettingsStore.cities_dir())
	DirAccess.make_dir_recursive_absolute(SettingsStore.climate_dir())
	DirAccess.make_dir_recursive_absolute(SettingsStore.loc_dir())
	SettingsStore.save_world("rw", {"seed": 1, "base_times": [], "base_dates": [
		{"id": "a1", "offset_days": 0}, {"id": "a2", "offset_days": 0}]})
	var fest := {"lists": {"L1": [{"id": "f1", "cal": "a1", "mid": "m1", "d": 1}]}}
	SettingsStore.save_world_festivals("rw", fest)
	SettingsStore.save_world_factions("rw", {"factions": {"fx": {"cities": ["c1"],
			"calendar": "a1", "calendar_alt": "", "festivals": ["L1"]}}})
	SettingsStore.save_localization_file(SettingsStore.loc_path("zh"), {
		"cities": {"c1": "城一"}, "worlds": {"rw": "测试世界"},
		"factions": {"fx": "某势力"}, "festivals": {"f1": "某节"}, "months": {}})
	for cid in ["c1", "c2"]:
		var cf := FileAccess.open(SettingsStore.climate_dir().path_join(cid + ".csv"), FileAccess.WRITE)
		cf.store_string("tmean,10,10,10,10,10,10,10,10,10,10,10,10
")
		cf.close()
		SettingsStore.save_city(cid, {"world": "rw", "calendar": "a1" if cid == "c1" else "",
				"calendar_alt": "", "festivals": ["L1"]})
	var prefs := SettingsStore.load_preferences()
	prefs["default_city"] = "c1"
	SettingsStore.save_preferences(prefs)
	# 错误路径
	_check(SettingsStore.rename_calendar("rw", "a1", "a2") == ERR_ALREADY_EXISTS, "历法重命名撞现有 id 拒绝")
	_check(SettingsStore.rename_calendar("rw", "zz", "a9") == ERR_DOES_NOT_EXIST, "未知历法重命名拒绝")
	# 历法重命名：世界条目 + 城市（仅引用者）+ 势力 + 节日条目 cal
	_check(SettingsStore.rename_calendar("rw", "a1", "a1x") == OK, "历法 a1 → a1x")
	var w := SettingsStore.load_world("rw")
	var ids: Array = []
	for bd in SettingsStore.calendar_entries(w):
		ids.append(str(bd.get("id", "")))
	_check(ids == ["a1x", "a2"], "世界条目 id 已改")
	var c1 := SettingsStore.load_city("c1")
	_check(str(c1.get("calendar", "")) == "a1x", "引用城市 calendar 同步")
	var c2 := SettingsStore.load_city("c2")
	_check(str(c2.get("calendar", "")) == "", "未引用城市不受影响")
	var fac := SettingsStore.load_world_factions("rw")
	_check(str(fac["factions"]["fx"]["calendar"]) == "a1x", "势力 calendar 同步")
	var fest2 := SettingsStore.load_world_festivals("rw")
	_check(str(fest2["lists"]["L1"][0]["cal"]) == "a1x", "节日条目 cal 同步")
	# 节日列表重命名：城市 + 势力 festivals 数组
	_check(SettingsStore.rename_festival_list("rw", "L1", "L2") == OK, "节日列表 L1 → L2")
	_check((SettingsStore.load_city("c2").get("festivals", []) as Array) == ["L2"], "城市 festivals 同步")
	_check((SettingsStore.load_world_factions("rw")["factions"]["fx"]["festivals"] as Array) == ["L2"],
			"势力 festivals 同步")
	# 势力重命名：键 + 本地化键
	_check(SettingsStore.rename_faction("rw", "fx", "fy") == OK, "势力 fx → fy")
	_check(SettingsStore.load_world_factions("rw")["factions"].has("fy"), "势力键已改")
	_check(SettingsStore.load_localization_file(SettingsStore.loc_path("zh")).data.get("factions", {}).has("fy"),
			"势力本地化键同步")
	# 城市重命名：csv/json 文件 + 势力成员 + 偏好 + 本地化键
	_check(SettingsStore.rename_city("c1", "c1r") == OK, "城市 c1 → c1r")
	_check(FileAccess.file_exists(SettingsStore.climate_dir().path_join("c1r.csv"))
			and not FileAccess.file_exists(SettingsStore.climate_dir().path_join("c1.csv")),
			"气候 CSV 文件已改名")
	_check(SettingsStore.load_localization_file(SettingsStore.loc_path("zh")).data.get("cities", {}).has("c1r"),
			"城市本地化键同步")
	_check((SettingsStore.load_world_factions("rw")["factions"]["fy"]["cities"] as Array) == ["c1r"],
			"势力成员列表同步")
	_check(str(SettingsStore.load_preferences().get("default_city", "")) == "c1r", "偏好 default_city 同步")
	# 世界重命名：文件 + 附属文件 + 城市 world 字段 + 本地化键
	_check(SettingsStore.rename_world("rw", "rw2") == OK, "世界 rw → rw2")
	_check(FileAccess.file_exists(SettingsStore.worlds_dir().path_join("rw2.json"))
			and FileAccess.file_exists(SettingsStore.worlds_dir().path_join("rw2.festivals.json"))
			and FileAccess.file_exists(SettingsStore.worlds_dir().path_join("rw2.factions.json")),
			"世界与附属文件已改名")
	_check(str(SettingsStore.load_city("c1r").get("world", "")) == "rw2", "城市 world 引用同步")
	_check(SettingsStore.load_localization_file(SettingsStore.loc_path("zh")).data.get("worlds", {}).has("rw2"),
			"世界本地化键同步")
	# 清理
	OS.set_environment("FF_DATA_DIR", "")
	for f in ["rw.json", "rw2.json", "rw2.festivals.json", "rw2.factions.json"]:
		DirAccess.remove_absolute(root.path_join("Worlds").path_join(f))
	for f in ["c1r.csv", "c2.csv", "c1r.json", "c2.json"]:
		var sub := "Climate" if f.ends_with(".csv") else "Cities"
		DirAccess.remove_absolute(root.path_join(sub).path_join(f))
	DirAccess.remove_absolute(root.path_join("Worlds"))
	DirAccess.remove_absolute(root.path_join("Cities"))
	DirAccess.remove_absolute(root.path_join("Climate"))
	DirAccess.remove_absolute(root.path_join("Localization"))
	DirAccess.remove_absolute(root)


## 27. 批F：伪公历引擎（气候基准/天数相差/种子绑绝对公历日）+ 条目重命名 + 资源索引。
func _run_pseudo_section() -> void:
	# 27.1 公元纪日往返
	var cf_fail := 0
	for probe: Array in [[1970, 1, 1], [1, 1, 2], [2026, 2, 4], [9999, 12, 31], [2000, 2, 29]]:
		var dv := AbsoluteCycles.days_from_civil(int(probe[0]), int(probe[1]), int(probe[2]))
		var back := AbsoluteCycles.civil_from_days(dv)
		if int(back.y) != int(probe[0]) or int(back.m) != int(probe[1]) or int(back.d) != int(probe[2]):
			cf_fail += 1
	_check(cf_fail == 0, "civil_from_days 往返 5 点（失败 %d）" % cf_fail)
	_check(AbsoluteCycles.days_since_year_one(0) == 719468, "公元1年起算基底 719468（1970-01-01）")
	# 27.2 伪公历引擎：4 个月伪世界 + 天数相差 3000277
	var cd := ClimateData.load_from_text(
		"tmean,10,20,30,40
thigh,15,25,35,45
tlow,5,15,25,35
raint,1,2,3,4
sunlight_h,6,7,8,9
humidity,70,60,50,40
", "p4")
	var pseudo := CalendarRules.normalize({
		"anchor": {"y": 3000, "m": 1, "d": 1, "g": {"y": 2000, "m": 1, "d": 1}},
		"months": [
			{"id": "p1", "days": 90}, {"id": "p2", "days": 90},
			{"id": "p3", "days": 90}, {"id": "p4", "days": 95},
		],
	})
	_check(not pseudo.is_empty(), "伪公历规则合法")
	# 旧「伪公历 + 天数相差」语义 = 帧字典 {part, part_base = 锚日绝对日 − 天数相差}
	var frame_pseudo := {"part": pseudo, "anchor_rules": pseudo, "part_g_ad": 0,
			"part_base": AbsoluteCycles.days_from_civil(2000, 1, 1) - 3000277}
	var e := WeatherEngine.new(cd, "pw", {}, {}, frame_pseudo)
	var r1 := e.day_report(3001, 2, 10)
	var r2 := e.day_report(3001, 2, 10)
	_check(r1["high"] == r2["high"] and r1["low"] == r2["low"], "伪公历空间逐日确定性")
	_check(is_finite(r1["high"]), "伪公历空间生成（高温有限）")
	_check(int(e.month_report(3001, 2)["days"]) == 90, "伪公历月长 = 90")
	_check(int(e.month_report(3001, 4)["days"]) == 95, "伪公历 4 月长 = 95（气候行数=伪公历月数）")
	_check(r1["high"] != e.day_report(3002, 2, 10)["high"], "跨伪年同月日天气互异（绝对日不同）")
	var e0 := WeatherEngine.new(cd, "pw", {}, {}, {"part": pseudo, "anchor_rules": pseudo,
			"part_g_ad": 0, "part_base": AbsoluteCycles.days_from_civil(2000, 1, 1)})
	_check(r1["high"] != e0.day_report(3001, 2, 10)["high"],
			"天数相差改变绝对日 → 种子不同（同伪日期）")
	# 27.3 节日条目重命名 + 资源索引（临时数据根）
	var root := "user://ff_selftest_res"
	OS.set_environment("FF_DATA_DIR", ProjectSettings.globalize_path(root))
	DirAccess.make_dir_recursive_absolute(SettingsStore.worlds_dir())
	DirAccess.make_dir_recursive_absolute(SettingsStore.cities_dir())
	DirAccess.make_dir_recursive_absolute(SettingsStore.climate_dir())
	DirAccess.make_dir_recursive_absolute(SettingsStore.loc_dir())
	SettingsStore.save_world("rw3", {"seed": 1, "base_times": [], "base_dates": [
		{"id": "a", "offset_days": 0}], "climate_base": "a"})
	SettingsStore.save_world_festivals("rw3", {"lists": {"A": [{"id": "f1", "cal": "a", "mid": "a", "d": 1}],
			"B": [{"id": "f1", "cal": "a", "mid": "a", "d": 2}]}})
	SettingsStore.save_localization_file(SettingsStore.loc_path("zh"), {"festivals": {"f1": "某节"}})
	var cf2 := FileAccess.open(SettingsStore.climate_dir().path_join("cc.csv"), FileAccess.WRITE)
	cf2.store_string("tmean,10,10,10,10,10,10,10,10,10,10,10,10
")
	cf2.close()
	SettingsStore.save_city("cc", {"world": "rw3", "calendar": "a", "calendar_alt": "", "festivals": ["A"]})
	_check(SettingsStore.rename_festival_entry("rw3", "f1", "F1x") == OK, "条目重命名（跨列表同 id 一起改）")
	var fest := SettingsStore.load_world_festivals("rw3")
	_check(str(fest["lists"]["A"][0]["id"]) == "F1x" and str(fest["lists"]["B"][0]["id"]) == "F1x",
			"两列表条目 id 均已改")
	_check(SettingsStore.load_localization_file(SettingsStore.loc_path("zh")).data.get("festivals", {}).has("F1x"),
			"festivals 本地化键同步")
	var idx := SettingsStore.resource_index("rw3")
	var kinds := {}
	for row in idx:
		kinds[str(row["kind"])] = str(row["id"])
	_check(kinds.has("calendar") and kinds.has("fentry") and kinds.has("city"), "资源索引含历法/条目/城市")
	var cal_row := {}
	for row in idx:
		if str(row["kind"]) == "calendar":
			cal_row = row
	_check((cal_row["refs"] as Array).size() >= 2, "历法引用计数（城市 + 节日条目）")
	_check(str(cal_row["note"]).contains("锚") and str(cal_row["note"]).contains("核"),
			"角色标记进索引（迁移后的 climate_base 载体 = 锚定+中核）")
	_check(SettingsStore.set_resource_tags("rw3", "felist:A", [" 桂正 ", "通用"]) == OK, "分组标记写入")
	var res := SettingsStore.load_world_resources("rw3")
	_check((res["tags"]["felist:A"] as Array) == ["桂正", "通用"], "分组标记去空白落盘")
	_check(SettingsStore.delete_calendar("rw3", "a") == ERR_BUSY, "守护删除：伪公历/被引用历法拒绝")
	_check(SettingsStore.delete_festival_entry("rw3", "F1x") == OK, "条目删除（无引用检查）")
	OS.set_environment("FF_DATA_DIR", "")
	DirAccess.remove_absolute(root.path_join("Worlds").path_join("rw3.json"))
	DirAccess.remove_absolute(root.path_join("Worlds").path_join("rw3.festivals.json"))
	DirAccess.remove_absolute(root.path_join("Worlds").path_join("rw3.resources.json"))
	DirAccess.remove_absolute(root.path_join("Cities").path_join("cc.json"))
	DirAccess.remove_absolute(root.path_join("Climate").path_join("cc.csv"))
	DirAccess.remove_absolute(root.path_join("Localization").path_join("zh.yaml"))
	for sub in ["Worlds", "Cities", "Climate", "Localization"]:
		DirAccess.remove_absolute(root.path_join(sub))
	DirAccess.remove_absolute(root)

## 28. 批J：锚定历/气候中核历——天体参数与太阳日、角色门槛、默认历、迁移等价、帧换算、城市匹配。
func _run_batch_j_section() -> void:
	# 28.1 太阳日与公转目标（批复①：金星逆行 / 水星 3:2 / gliese832c 口径核对）
	var w_earth := {"orbital_days": 365.2422, "rotation_days": 0.99727}
	_check(absf(SettingsStore.solar_day_days(w_earth) - 1.0) < 0.0001, "地球太阳日 ≈ 1.000")
	_check(absf(SettingsStore.orbital_year_solar(w_earth) - 365.2422) < 0.001, "地球公转目标 ≈ 365.2422 太阳日")
	var w_venus := {"orbital_days": 224.701, "rotation_days": -243.025}
	_check(absf(SettingsStore.solar_day_days(w_venus) - 116.75) < 0.01, "金星逆行太阳日 ≈ 116.75（自转取负）")
	var w_mer := {"orbital_days": 87.969, "rotation_days": 58.646}
	_check(absf(SettingsStore.solar_day_days(w_mer) - 175.94) < 0.05, "水星太阳日 ≈ 175.9（3:2 共振）")
	var w_gl := {"orbital_days": 36.0, "rotation_days": 1.7}
	_check(absf(SettingsStore.solar_day_days(w_gl) - 1.784) < 0.001, "gliese832c 太阳日 ≈ 1.784")
	_check(absf(SettingsStore.orbital_year_solar(w_gl) - 20.176) < 0.001, "gliese832c 年 ≈ 20.18 太阳日")
	_check(SettingsStore.is_tidal_lock({"orbital_days": 200.0, "rotation_days": 200.0}), "自转=公转 → 潮汐锁定")
	_check(SettingsStore.is_tidal_lock({"orbital_days": 200.0, "rotation_days": 250.0}), "比值 1.25 边界 → 半锁定")
	_check(not SettingsStore.is_tidal_lock({"orbital_days": 200.0, "rotation_days": 260.0}), "比值 1.3 → 非锁定（0.0.3 公转型）")
	_check(not SettingsStore.is_tidal_lock({"orbital_days": 200.0, "rotation_days": 150.0}), "比值 0.75 → 非锁定")
	_check(SettingsStore.is_tidal_lock(w_venus), "真金星比值 1.08 → 当前按锁定拒绝（0.0.3 再议）")
	# 28.2 默认锚定历（批复⑤：裁剪公历 + 余数尾月）
	var w181 := {"orbital_days": 182.0, "rotation_days": 1.0}  # 目标 181 太阳日
	var da2 := SettingsStore.default_anchor_rules(w181)
	_check(CalendarRules.days_in_year(da2, 2026) == 181, "裁剪公历 181 天 = 一月~六月整月")
	_check(CalendarRules.month_mean_lengths(da2).size() == 6, "裁剪公历 181 天 → 6 个月")
	var w182 := {"orbital_days": 183.0, "rotation_days": 1.0}  # 目标 182 → 七月余 1 天
	var da3 := SettingsStore.default_anchor_rules(w182)
	_check(CalendarRules.days_in_year(da3, 2026) == 182, "余数并入尾月（182 = 6 整月 + 七月 1 天）")
	var da1 := SettingsStore.default_anchor_rules(w_earth)
	# 批J 反馈修正后 = 各月理论平均加算：400 年窗对公历恰好精确（97 闰/400）→ 365.2425
	_check(absf(CalendarRules._mean_year_len(da1) - 365.2425) < 0.001,
			"默认锚定历（地球）公历置闰均值 365.2425（理论均值，非窗口估算）")
	# 用户反例口径：25 年闰 5 天、锚年恰在闰后——19 年窗会漏掉整个循环，理论均值必须含它
	# （算术式写法：4.7.2 Expression 三元式恒取首支，批J 探针实锤——生成器已改算术式）
	var cyc := CalendarRules.normalize({"anchor": {"y": 10226, "m": 1, "d": 1,
			"g": {"y": 10226, "m": 1, "d": 1}},
			"months": [{"id": "a", "days": {"expr": "20 + 5 * int(posmod(y - 10225, 25) == 0)"}}]})
	_check(absf(CalendarRules._mean_year_len(cyc) - 20.2) < 0.001,
			"25 年闰 5 天的理论均值 = 20 + 5/25 = 20.2（闰在窗外也计入）")
	var seqm := CalendarRules.normalize({"anchor": {"y": 10226, "m": 1, "d": 1,
			"g": {"y": 10226, "m": 1, "d": 1}},
			"months": [{"id": "a", "days": {"seq": [30.0, 29.0], "from": 10226}}]})
	_check(absf(CalendarRules._mean_year_len(seqm) - 29.5) < 0.0001, "数列月理论均值 = 数列均值（精确 29.5）")
	# 生成器算术式的逐年求值回归（三元式在 4.7.2 恒取首支，禁用）
	var leap_g := CalendarRules.normalize({"anchor": {"y": 10226, "m": 1, "d": 1,
			"g": {"y": 10226, "m": 1, "d": 1}},
			"months": [{"id": "a", "days": {"expr": "30 + 1 * int((posmod(y, 4) == 0 and posmod(y, 100) != 0) or posmod(y, 400) == 0)"}}]})
	_check(CalendarRules.days_in_year(leap_g, 10240) == 31 and CalendarRules.days_in_year(leap_g, 10241) == 30,
			"公转式置闰算术式逐年求值正确（闰 31/平 30）")
	var leap_c := CalendarRules.normalize({"anchor": {"y": 10226, "m": 1, "d": 1,
			"g": {"y": 10226, "m": 1, "d": 1}},
			"months": [{"id": "a", "days": {"expr": "20 + 5 * int(posmod(y - 10225, 25) == 0)"}}]})
	_check(CalendarRules.days_in_year(leap_c, 10250) == 25 and CalendarRules.days_in_year(leap_c, 10251) == 20,
			"周期置闰算术式逐年求值正确（闰 25/平 20）")
	# 28.3 默认气候中核历（批复③：均分 12 月；年首绑锚历）
	var dc := SettingsStore.default_core_rules(w_earth, da1)
	_check(not dc.is_empty(), "默认中核历（地球）= 12 月均分")
	var lens := CalendarRules.month_mean_lengths(dc)
	_check(lens.size() == 12 and is_equal_approx(float(lens[0]), 31.0) and is_equal_approx(float(lens[11]), 30.0),
			"均分 = 5×31 + 7×30")
	var acc := 0
	for v in lens:
		acc += int(round(v))
	_check(acc == 365, "均分合计 365 天")
	var dcg := SettingsStore.default_core_rules(w_gl, da1)
	_check(CalendarRules.month_mean_lengths(dcg).size() == 12, "gliese 20 天年也均分 12 月（8×2 + 4×1）")
	var dcs := SettingsStore.default_core_rules({"orbital_days": 6.0, "rotation_days": 1.0}, da1)
	_check(dcs.is_empty(), "目标 < 12 太阳日 → 无默认中核历（需自建）")
	# 28.4 角色门槛（批复②③）
	var greg := CalendarRules.normalize({"anchor": {"y": 2026, "m": 1, "d": 1},
			"months": SettingsStore.gregorian_month_spec()})
	_check(not greg.is_empty(), "公历月表规则合法")
	_check(SettingsStore.core_month_variance(greg) < sqrt(365.2425) * 0.5, "公历月长方差 ≈0.8 过关（≤ √年长/2 ≈ 9.55）")
	_check(SettingsStore.core_gate({}, greg, "").is_empty(), "公历过中核历门槛（无闰月/方差/互异）")
	var wild := CalendarRules.normalize({"anchor": {"y": 2026, "m": 1, "d": 1},
			"months": [{"id": "a", "days": 5}, {"id": "b", "days": 300}]})
	_check(not SettingsStore.core_gate({}, wild, "").is_empty(), "5/300 月长方差超限 → 拒绝")
	var ins := CalendarRules.normalize({"anchor": {"y": 1, "m": 1, "d": 1},
			"months": [{"id": "a", "days": 30}, {"id": "b", "days": 30}],
			"inserts": [{"after": "a", "id": "r", "when": "1", "days": 3}]})
	_check(not SettingsStore.core_gate({}, ins, "").is_empty(), "含插入月 → 拒绝")
	var twelve := []
	for k in 12:
		twelve.append({"id": "z%d" % (k + 1), "days": 30})
	var w12 := {"calendars": [
		{"id": "c1", "core": true, "rules": {"anchor": {"y": 2026, "m": 1, "d": 1}, "months": SettingsStore.gregorian_month_spec()}},
		{"id": "c2", "core": true, "rules": {"anchor": {"y": 1, "m": 1, "d": 1}, "months": twelve}},
	]}
	var c2n := CalendarRules.normalize(w12["calendars"][1]["rules"])
	_check(not SettingsStore.core_gate(w12, c2n, "c2").is_empty(), "两个月数相同的中核历 → 互异拒绝")
	var six := []
	for k in 6:
		six.append({"id": "s%d" % (k + 1), "days": 61})
	var w13 := {"calendars": [
		{"id": "c1", "core": true, "rules": {"anchor": {"y": 2026, "m": 1, "d": 1}, "months": SettingsStore.gregorian_month_spec()}},
		{"id": "c3", "core": true, "rules": {"anchor": {"y": 1, "m": 1, "d": 1}, "months": six}},
	]}
	_check(SettingsStore.core_gate(w13, CalendarRules.normalize(w13["calendars"][1]["rules"]), "c3").is_empty(),
			"月数互异（12 vs 6）→ 通过")
	# 28.5 锚定门槛（批复①：≤ 0.1 太阳日/年）
	_check(SettingsStore.anchor_gate(w_earth, greg).is_empty(), "公历 vs 地球公转偏差 0.0003 → 锚定过关")
	var lunar_like := CalendarRules.normalize({"anchor": {"y": 1, "m": 1, "d": 1},
			"months": [{"id": "a", "days": 30}, {"id": "b", "days": 29}]})
	_check(not SettingsStore.anchor_gate(w_earth, lunar_like).is_empty(), "59 天年 vs 365.24 → 锚定拒绝")
	# 28.6 迁移等价 + 帧换算（旧公式 vs 新公式逐位对账）
	var mig := {
		"seed": "", "base_times": [],
		"base_dates": [
			{"id": "Xnidnisie", "offset_days": 3000277.0},
			{"id": "sol", "offset_days": 0.0, "rules": {
				"anchor": {"y": 10226, "m": 1, "d": 1, "g": {"y": 10226, "m": 2, "d": 4}},
				"months": [{"id": "m1", "days": 30}, {"id": "m2", "days": 30},
					{"id": "m3", "days": 31}, {"id": "m4", "days": 31},
					{"id": "m5", "days": 31}, {"id": "m6", "days": {"expr": "31 + int((posmod(y, 4) == 0 and posmod(y, 100) != 0) or posmod(y, 400) == 0)"}},
					{"id": "m7", "days": 31}, {"id": "m8", "days": 30}, {"id": "m9", "days": 30},
					{"id": "m10", "days": 30}, {"id": "m11", "days": 30}, {"id": "m12", "days": 30}],
			}},
		],
		"climate_base": "",
	}
	var m2 := SettingsStore._migrate_world(mig.duplicate(true))
	_check(m2.has("calendars") and not m2.has("base_dates") and not m2.has("climate_base"),
			"迁移：base_dates→calendars，climate_base 退役")
	_check(bool((m2["calendars"][0] as Dictionary).get("anchor", false))
			and bool((m2["calendars"][0] as Dictionary).get("core", false)),
			"迁移：伪公历载体（offset≠0 无 rules）自动获得锚定+中核角色（climate_base 被清空也按裁定恢复）")
	var y0 := AbsoluteCycles.civil_from_days(AbsoluteCycles.days_from_civil(2026, 1, 1) + 3000277)
	var xni_raw: Dictionary = (m2["calendars"][0] as Dictionary)["rules"]
	_check(int(xni_raw["anchor"]["y"]) == int(y0.y), "迁移：物化公历锚年 Y0 = 2026-01-01 + 3000277 天")
	var wj := {
		"orbital_days": 365.2422, "rotation_days": 0.99727,
		"anchor_calendar": "Xnidnisie", "world_core": "Xnidnisie",
		"calendars": (m2["calendars"] as Array),
	}
	var frame := SettingsStore.engine_frame(wj, 12)
	_check(bool(frame["match_ok"]) and str(frame["match_id"]) == "Xnidnisie", "12 月 CSV → 世界中核历匹配")
	_check(bool(frame["seed_same"]) and is_zero_approx(float(frame["part_g_ad"])),
			"锚历本体作分区：帧常数 0、种子同轨")
	var part: Dictionary = frame["part"]
	# 旧引擎键位：abs(伪日期 X) = days_greg(X) − 天数相差（X = 物化锚年 Y0 内任取一天）
	var abs_new := CalendarRules.date_to_day_id(part, int(y0.y), "m12", 15) + int(frame["part_base"])
	var abs_old := AbsoluteCycles.days_from_civil(int(y0.y), 12, 15) - 3000277
	_check(abs_new == abs_old, "种子绝对日逐位等价旧引擎（abs(伪日期) = days_greg − 天数相差）")
	var gad := SettingsStore.display_g_ad(frame["anchor_rules"],
			CalendarRules.normalize((m2["calendars"][1] as Dictionary)["rules"]))
	var probe_day := AbsoluteCycles.days_from_civil(2026, 12, 1)
	var ad := CalendarRules.day_from_unix(frame["anchor_rules"], probe_day * 86400)
	var dn_new := ad - gad
	var dn_old := probe_day + 3000277 - AbsoluteCycles.days_from_civil(10226, 2, 4)
	_check(dn_new == dn_old, "显示历法天数新旧公式逐位一致（现实 + 天数相差 − 锚日）")
	var sdd := CalendarRules.day_to_date(frame["part"], ad)
	var gdd := AbsoluteCycles.civil_from_days(probe_day + 3000277)
	_check(int(sdd.y) == int(gdd.y) and int(sdd.mi) == int(gdd.m) and int(sdd.d) == int(gdd.d),
			"锚历日期 = 旧伪公历日期 civil(现实 + 天数相差)")
	# 28.7 城市匹配（批J：CSV 月数 → 中核历；跨核 doy 换算）
	var core6 := {
		"id": "core6", "core": true, "rules": {
			"anchor": {"y": 5000, "m": 1, "d": 1, "g": {"y": 5000, "m": 1, "d": 1}},
			"months": [{"id": "a", "days": 30}, {"id": "b", "days": 30}, {"id": "c", "days": 31},
				{"id": "d", "days": 30}, {"id": "e", "days": 31}, {"id": "f", "days": 30}],
		}}
	var w3 := {
		"orbital_days": 365.2422, "rotation_days": 0.99727,
		"anchor_calendar": "Xnidnisie", "world_core": "Xnidnisie",
		"calendars": (m2["calendars"] as Array) + [core6],
	}
	var m6 := SettingsStore.engine_frame(w3, 6)
	_check(bool(m6["match_ok"]) and str(m6["match_id"]) == "core6" and not bool(m6["match_is_world"]),
			"6 月 CSV → 非世界核心的 6 月中核历")
	_check(not bool(m6["seed_same"]) and int(m6["y_off"]) == 0,
			"跨中核历走 doy 换算；两历年首各绑框架年首 → 年号偏移 0")
	var m9 := SettingsStore.engine_frame(w3, 9)
	_check(not bool(m9["match_ok"]) and not str(m9["match_msg"]).is_empty(), "9 月 CSV 无匹配 → 报错信息")
	var core6n := CalendarRules.normalize(core6["rules"])
	_check(CalendarRules.year_start_day(core6n, 5000) == 0, "year_start_day 公开包装（锚年原点 = 0）")
	_check(CalendarRules.year_start_day(core6n, 5001) == 182, "year_start_day 跨年累计（5001 年首 = 锚年 182 天）")
	_check(CalendarRules.month_mean_lengths(core6n).size() == 6, "month_mean_lengths 采样（6 月）")


## 29. 批K：副历法下标数字词法（汉字数字 / 罗马数字）。
func _run_batch_k_section() -> void:
	_check(AbsoluteCycles.hanzi_numeral(1) == "一" and AbsoluteCycles.hanzi_numeral(9) == "九"
			and AbsoluteCycles.hanzi_numeral(10) == "十" and AbsoluteCycles.hanzi_numeral(14) == "十四"
			and AbsoluteCycles.hanzi_numeral(20) == "二十" and AbsoluteCycles.hanzi_numeral(21) == "二十一"
			and AbsoluteCycles.hanzi_numeral(30) == "三十" and AbsoluteCycles.hanzi_numeral(39) == "三十九",
			"汉字数字词法（副历法下标，批K 批复 1b）")
	_check(AbsoluteCycles.roman_numeral(1) == "I" and AbsoluteCycles.roman_numeral(4) == "IV"
			and AbsoluteCycles.roman_numeral(9) == "IX" and AbsoluteCycles.roman_numeral(14) == "XIV"
			and AbsoluteCycles.roman_numeral(40) == "XL" and AbsoluteCycles.roman_numeral(90) == "XC"
			and AbsoluteCycles.roman_numeral(2026) == "MMXXVI",
			"罗马数字词法（减写法，副历法下标）")
	_check(AbsoluteCycles.hanzi_numeral(0) == "0" and AbsoluteCycles.roman_numeral(4000) == "4000",
			"越界回退阿拉伯数字")


## 30. 气候现象 M1：门限机制数学复核（批复 §五-2）+ 现象分担/倍乘行访问器。
func _run_phen_m1_section() -> void:
	# T5 恒等式：u~U(0,1)，u<τ 即雨，实际雨量=潜在量 L（月均值 rmean/(τ·days)）
	# → E[月总量] = days·τ·L̄ = rmean 逐月精确；E[雨日数] = τ·days = raint。
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261203
	var tau := 0.4
	var days := 30
	var rmean := 100.0
	var lbar := rmean / (tau * days)
	var tot_acc := 0.0
	var rd_acc := 0.0
	var months := 400
	for k in months:
		var tot := 0.0
		var rd := 0.0
		for d in days:
			var l := rng.randf_range(lbar * 0.2, lbar * 1.8)
			var u := rng.randf()
			if u < tau:
				tot += l
				rd += 1.0
		tot_acc += tot / float(months)
		rd_acc += rd / float(months)
	_check(absf(tot_acc - rmean) < 3.0,
			"门限机制：400 月平均总量 %.2f ≈ rmean 100（恒等式成立）" % tot_acc)
	_check(absf(rd_acc - tau * days) < 0.6,
			"门限机制：400 月平均雨日 %.2f ≈ τ·days = 12" % rd_acc)
	var cd := ClimateData.load_from_text(
		"tmean,10,20,30,40
raint,1,2,3,4
现象分担-taifeng,0.1,0.5,0,0
气候表现-taifeng,1.2,0.8,1,1
", "pt")
	_check(cd != null and absf(cd.phen_share("taifeng", 2) - 0.5) < 0.001,
			"现象分担行解析（城市×月份，批复 §五-5）")
	_check(absf(cd.phen_sensitivity("taifeng", 1) - 1.2) < 0.001, "气候表现倍乘行消费")
	_check(cd.phen_ids().has("taifeng"), "分担现象 id 清单")
	_check(cd.phen_share("none", 1) == 0.0 and cd.phen_sensitivity("none", 1) == 1.0,
			"未声明现象 = 全背景 / 倍乘 1.0（向后兼容）")


func dict_duplicate(x: Dictionary) -> Dictionary:
	return x.duplicate(true)


## 31. 气候现象 M2：ADSR 纯函数形状 / 覆盖增温 / 门限位移 / 确定性（直接注入 frame）。
func _run_phen_m2_section() -> void:
	# ADSR 命中相位纯函数（批Q：命中后 A/D，然后无限延音；释放锚定覆盖终止）
	_check(WeatherEngine.adsr_hold(-1.0, 12.0, 12.0, 154.0 / 256.0) == 0.0, "命中前 = 0")
	_check(is_equal_approx(WeatherEngine.adsr_hold(12.0, 12.0, 12.0, 154.0 / 256.0), 1.0),
			"A 段末 = 最大力度 1")
	_check(absf(WeatherEngine.adsr_hold(24.0, 12.0, 12.0, 154.0 / 256.0) - 154.0 / 256.0) < 0.02,
			"D 段末 = 延音电平 S/256")
	_check(absf(WeatherEngine.adsr_hold(48.0, 12.0, 12.0, 154.0 / 256.0) - 154.0 / 256.0) < 0.02,
			"延音 = S/256")
	_check(absf(WeatherEngine.adsr_hold(3600.0, 12.0, 12.0, 154.0 / 256.0) - 154.0 / 256.0) < 0.02,
			"延音不放不结束：命中 150 天后仍 = S/256（不再锚定寿命）")
	# life 旧→新迁移（整数小时 / S 0..256）
	var ln := WeatherEngine.life_norm({"attack": 0.5, "decay": 1.0, "sustain_level": 0.6,
			"sustain_days": 3.0, "release": 2.0})
	_check(int(ln["attack"]) == 12 and int(ln["decay"]) == 24 and int(ln["sustain"]) == 154
			and int(ln["release"]) == 48 and not ln.has("sustain_days"),
			"life 旧→新迁移：0.5/1.0/0.6/2.0 天 → 12/24/154/48 整数小时，sustain_days 弃用")
	var ln2 := WeatherEngine.life_norm({"attack": 1.4, "decay": 0.0, "sustain": 300, "release": 7.6})
	_check(int(ln2["attack"]) == 1 and int(ln2["decay"]) == 0 and int(ln2["sustain"]) == 256
			and int(ln2["release"]) == 8, "life 新格式取整 + S 钳制 0..256")
	# 因子力度字典（批M：targets = {现象id: 力度}；缺省 = 0 无影响）
	_check(WeatherEngine._factor_degree({"taifeng": 0.8}, "taifeng") == 0.8
			and WeatherEngine._factor_degree({"taifeng": 0.8}, "storm") == 0.0,
			"因子力度字典：按现象取力度，未列 = 0")
	# 合成世界 + 测试现象（p_per_day=1 → 几乎恒有过境；小经度窗保证覆盖）
	var cd := ClimateData.load_from_text(
		"tmean,10,10,10,10
thigh,12,12,12,12
tlow,8,8,8,8
rmean,3,3,3,3
raint,2,2,2,2
snowt,0,0,0,0
sunlight_h,8,8,8,8
humidity,60,60,60,60
", "pw2")
	var rules4 := CalendarRules.normalize({"anchor": {"y": 1, "m": 1, "d": 1, "g": {"y": 2000, "m": 1, "d": 1}},
			"months": [{"id": "m1", "days": 30}, {"id": "m2", "days": 30},
				{"id": "m3", "days": 30}, {"id": "m4", "days": 30}]})
	var world := {"seed": "", "monthly_total_strength": 0.0,
			"map": {"lat_top": 10.0, "lat_bottom": 0.0, "lon_span": 40.0, "center_long": 20.0}}
	var phen := [{
		"id": "testp",
		"origin": {"p_per_day": 1.0, "lat_min": 0.0, "lat_max": 5.0, "season": [1, 12]},
		"duration_hours": [48.0, 48.0],
		"shape": {"type": "ellipse", "axes_km": [4000.0, 4000.0]},
		"rules": {"temp_high": 5.0, "temp_low": 5.0, "cloud": 0.5, "rain_bias": 3.0},
		"life": {"attack": 12, "decay": 12, "sustain": 154, "release": 12},
	}]
	var frame := {"part": rules4, "anchor_rules": rules4, "phenomena": phen,
			"match_ok": true, "match_id": "", "core_id": ""}
	var eng := WeatherEngine.new(cd, "pw2w", world, {"lati": 2.0, "long": 20.0}, frame)
	var eng0 := WeatherEngine.new(cd, "pw2w", world, {"lati": 2.0, "long": 20.0},
			{"part": rules4, "anchor_rules": rules4, "phenomena": [], "match_ok": true})
	var mr := eng.month_report(3, 2)
	var mr0 := eng0.month_report(3, 2)
	var hi_p := 0.0
	var hi_0 := 0.0
	for e in mr.day_entries:
		hi_p += float(e.high)
	for e in mr0.day_entries:
		hi_0 += float(e.high)
	_check(hi_p - hi_0 > 30.0,
			"现象覆盖月平均高温抬升（带现象 %.1f vs 无 %.1f，特征 Δ5×包络）" % [hi_p / 30.0, hi_0 / 30.0])
	_check(int(mr.rain_target) >= int(mr0.rain_target) - 2
			and mr.rain_prob > 0.3,
			"门限位移：现象月雨日显著多于背景（%d vs %d）" % [int(mr.rain_target), int(mr0.rain_target)])
	var a2 := eng.day_report(3, 2, 10)
	var b2 := eng.day_report(3, 2, 10)
	_check(a2["high"] == b2["high"], "现象引擎逐日确定性")
	var mx := eng.month_report(3, 4)
	_check(is_finite(mx.day_entries[0].high), "门限+现象引擎月末生成正常")
	# —— 路线折中关键帧（批M）：逐点 dur（小时）行进 + 逐实体 w 偏差（km）——
	var rt := eng._norm_route({"d": "M 0.25,0.5 L 0.75,0.5", "weight": 1.0,
			"ann": [{"dur": 48, "w": 0}, {"dur": 0, "w": 0}]}, 10.0)
	var p0: Dictionary = eng._route_pos_time(rt, 0.0, [])
	var pm: Dictionary = eng._route_pos_time(rt, 24.0, [])
	var p1: Dictionary = eng._route_pos_time(rt, 96.0, [])
	_check(absf(float(p0.long) - 10.0) < 0.01 and absf(float(p0.lat) - 5.0) < 0.01,
			"路线 pt=0 在首顶点（地图窗换算）")
	_check(absf(float(pm.long) - 20.0) < 0.02, "pt=24h（48h 段中点）行进到经度 20")
	_check(absf(float(p1.long) - 30.0) < 0.01, "pt 超总时长 → 停在末顶点（经度 30）")
	# 实体偏差：km 偏移经纬度换算；固定不随 pt 抖动、可确定复现
	var offs := [Vector2(100, 0), Vector2(0, 0)]
	var pd0: Dictionary = eng._route_pos_time(rt, 24.0, offs)
	var pd1: Dictionary = eng._route_pos_time(rt, 24.0, offs)
	var exp_off := 50.0 / (111.32 * cos(deg_to_rad(5.0)))
	_check(absf(float(pd0.long) - (20.0 + exp_off)) < 0.02,
			"w 偏差插值：段中点偏移 = 100km 之半换算经度（%.3f）" % exp_off)
	_check(float(pd0.long) == float(pd1.long), "实体实际路径固定（同一 offs 复现一致）")
	var rt3 := eng._norm_route({"d": "M 0.25,0.5 L 0.75,0.5"}, 10.0)
	var th := float(rt3["total_h"])
	_check(th > 215.0 and th < 232.0,
			"旧路线无 ann → 时长按 speed_kmh 等速推导（20° ≈ 2226km / 10km/h ≈ %.0f h）" % th)
	var pzero: Dictionary = eng._route_pos_time(rt, -5.0, [])
	_check(absf(float(pzero.long) - 10.0) < 0.01, "负路径小时 → 首顶点（钳制）")
	# —— 释放尾（批Q）：Sustain 不放不结束，R 从覆盖终止起算——
	# season [4,4] → 出生日=4,16,28,…（每 12 天一胎）；路线自城市正上空出发向东驶离：
	# 每胎只覆盖出生日与次日，月 4 内形成确定的「覆盖对 + 释放尾」节拍
	var phen_t := [dict_duplicate(phen[0])]
	phen_t[0]["rules"] = {"temp_high": 5.0, "temp_low": 0.0, "cloud": 0.0, "rain_bias": 0.0}
	phen_t[0]["life"] = {"attack": 0, "decay": 0, "sustain": 256, "release": 24}
	phen_t[0]["origin"] = {"p_per_day": 1.0, "lat_min": 0.0, "lat_max": 5.0,
			"season": [4, 4], "where": "any"}
	phen_t[0]["routes"] = [{"d": "M 0.5,0.5 L 1.5,0.5", "weight": 1.0,
			"ann": [{"dur": 48, "w": 0}, {"dur": 0, "w": 0}]}]
	phen_t[0]["duration_hours"] = [48.0, 48.0]
	var eng_t := WeatherEngine.new(cd, "pw2w", world, {"lati": 2.0, "long": 20.0},
			{"part": rules4, "anchor_rules": rules4, "phenomena": phen_t, "match_ok": true})
	var fld: Dictionary = eng_t._phen_day_field(3, 4, 30, PackedStringArray())
	_check(float(fld["th"][9]) > 1.0, "覆盖日有效果（命中相位=延音电平）")
	_check(float(fld["th"][11]) > 1.0,
			"离开后的次日（未覆盖）仍有释放尾效果（%.2f）" % float(fld["th"][11]))
	_check(float(fld["th"][12]) > 0.5 and float(fld["th"][12]) < float(fld["th"][11]),
			"释放尾单调衰减（%.2f < %.2f）" % [float(fld["th"][12]), float(fld["th"][11])])
	_check(float(fld["th"][13]) == 0.0, "释放尾 R=24h → 离开两天后归零")
	# —— FFV 路线 SVG（批N：外来命名空间承载关键帧+拓展数据）——
	var src_routes := [{"d": "M 0.25,0.5 L 0.75,0.5", "weight": 1.5,
			"ann": [{"dur": 24, "w": 0}, {"dur": 36, "w": 30}]}]
	var svg_text: String = FfvRoutes.export_svg(src_routes)
	var back: Array = FfvRoutes.import_svg(svg_text)
	_check(back.size() == 1 and str(back[0]["d"]) == "M 0.25,0.5 L 0.75,0.5"
			and absf(float(back[0]["weight"]) - 1.5) < 0.001
			and int(back[0]["ann"][0]["dur"]) == 24 and int(back[0]["ann"][1]["w"]) == 30,
			"FFV 路线 SVG 导出→导入回环一致（关键帧+拓展数据）")
	_check(svg_text.contains("xmlns:ffv=") and svg_text.contains("<path"),
			"FFV = 合法 SVG（渲染器按规范忽略 ffv: 拓展属性）")
	var back0: Array = FfvRoutes.import_svg(
			"<svg xmlns=\"http://www.w3.org/2000/svg\"><path d=\"M 0.1,0.2 L 0.3,0.4\"/></svg>")
	_check(back0.size() == 1 and (back0[0]["ann"] as Array).is_empty()
			and absf(float(back0[0]["weight"]) - 1.0) < 0.001,
			"无 ffv 标注的 SVG 也可导入（ann 留空 → 速度推导）")
	# —— 形状动态随机（批O）：每小时一帧随机游走，阻力 (1−d/D)、越界强制拉回 ——
	var phen_w := [dict_duplicate(phen[0])]
	phen_w[0]["shape_rand_km"] = 50.0
	var routes_w := [{"d": "M 0.25,0.5 L 0.75,0.5", "weight": 1.0,
			"ann": [{"dur": 24, "w": 100}, {"dur": 0, "w": 100}]}]
	phen_w[0]["routes"] = routes_w
	var eng_w := WeatherEngine.new(cd, "pw2w", world, {"lati": 2.0, "long": 20.0},
			{"part": rules4, "anchor_rules": rules4, "phenomena": phen_w, "match_ok": true})
	var eng_w2 := WeatherEngine.new(cd, "pw2w", world, {"lati": 2.0, "long": 20.0},
			{"part": rules4, "anchor_rules": rules4, "phenomena": phen_w, "match_ok": true})
	var iws: Array = eng_w._instances_for(3, phen_w[0], 0)
	var maxd := 0.0
	var moved := false
	for iw in iws:
		eng_w._apply_factors(3, [iw])
		for wframe in iw["hourly"]:
			for o in wframe["walk"]:
				maxd = maxf(maxd, (o as Vector2).length())
				moved = moved or (o as Vector2).length() > 0.5
	_check(moved, "形状动态随机：游走确实发生（有非零位移帧）")
	_check(maxd <= 100.0 + 0.001,
			"游走有界：全部帧全部顶点 ≤ ffv:dev 最远距离 100 km（实测 %.1f）" % maxd)
	var iws2: Array = eng_w2._instances_for(3, phen_w[0], 0)
	for k in iws2.size():
		eng_w2._apply_factors(3, [iws2[k]])
		eng_w._apply_factors(3, [iws[k]])
	var same := true
	for k in mini(iws.size(), iws2.size()):
		var a: Array = iws[k]["hourly"]
		var b: Array = iws2[k]["hourly"]
		if a.size() != b.size():
			same = false
			break
		for f2i in a.size():
			var wa: Array = a[f2i]["walk"]
			var wb: Array = b[f2i]["walk"]
			if wa.size() != wb.size():
				same = false
				break
			for vi in wa.size():
				if not ((wa[vi] as Vector2).is_equal_approx(wb[vi])):
					same = false
					break
	_check(same, "游走逐帧确定性（同种子两次积分一致）")
	var phen_z := [dict_duplicate(phen[0])]
	phen_z[0]["shape_rand_km"] = 0.0
	phen_z[0]["routes"] = routes_w
	var eng_z := WeatherEngine.new(cd, "pw2w", world, {"lati": 2.0, "long": 20.0},
			{"part": rules4, "anchor_rules": rules4, "phenomena": phen_z, "match_ok": true})
	var izs: Array = eng_z._instances_for(3, phen_z[0], 0)
	var all_zero := true
	for iz in izs:
		eng_z._apply_factors(3, [iz])
		for wframe in iz["hourly"]:
			for o in wframe["walk"]:
				if (o as Vector2).length() > 0.0:
					all_zero = false
	_check(all_zero, "强度 0 = 游走关闭（全零位移，向后兼容）")


## 32. 气候现象 M3：渐近补偿——补偿开 → 多年系综回归气候表；补偿关 → 现象推高均值。
func _run_phen_m3_section() -> void:
	var cd := ClimateData.load_from_text(
		"tmean,10,10,10,10\nthigh,12,12,12,12\ntlow,8,8,8,8\nrmean,3,3,3,3\nraint,2,2,2,2\nsnowt,0,0,0,0\nsunlight_h,8,8,8,8\nhumidity,60,60,60,60\n", "pw3")
	var rules4 := CalendarRules.normalize({"anchor": {"y": 1, "m": 1, "d": 1, "g": {"y": 2000, "m": 1, "d": 1}},
			"months": [{"id": "m1", "days": 30}, {"id": "m2", "days": 30},
				{"id": "m3", "days": 30}, {"id": "m4", "days": 30}]})
	var world := {"seed": "", "monthly_total_strength": 0.0,
			"map": {"lat_top": 10.0, "lat_bottom": 0.0, "lon_span": 40.0, "center_long": 20.0}}
	var phen := [{
		"id": "testp",
		"origin": {"p_per_day": 0.3, "lat_min": 0.0, "lat_max": 5.0, "season": [1, 12]},
		"duration_hours": [48.0, 48.0],
		"shape": {"type": "ellipse", "axes_km": [4000.0, 4000.0]},
		# cloud/rain_bias 置 0：补偿恒等式只平衡 th/tl 通道，度量须不被云雨耦合污染
		"rules": {"temp_high": 5.0, "temp_low": 5.0, "cloud": 0.0, "rain_bias": 0.0},
		"life": {"attack": 12, "decay": 12, "sustain": 154, "release": 12},
	}]
	var years := 60
	var acc_on := 0.0
	var acc_off := 0.0
	var acc_on_m := 0.0
	var acc_off_m := 0.0
	var acc_base_m := 0.0
	var w_on := {"seed": "", "monthly_total_strength": 0.0, "annual_compensation": 1.0,
			"map": {"lat_top": 10.0, "lat_bottom": 0.0, "lon_span": 40.0, "center_long": 20.0}}
	var w_off := world
	var city := {"lati": 2.0, "long": 20.0, "climate_stability": 1.0}
	for k in years:
		var yr := 100 + k
		var e_on := WeatherEngine.new(cd, "pw3w", w_on, city,
				{"part": rules4, "anchor_rules": rules4, "phenomena": phen, "match_ok": true})
		var e_off := WeatherEngine.new(cd, "pw3w", w_off, city,
				{"part": rules4, "anchor_rules": rules4, "phenomena": phen, "match_ok": true})
		var e_base := WeatherEngine.new(cd, "pw3w", w_off, city,
				{"part": rules4, "anchor_rules": rules4, "phenomena": [], "match_ok": true})
		var mr_base: Dictionary = e_base.month_report(yr, 3)
		var m_base := 0.0
		for de in mr_base.day_entries:
			m_base += float(de.high)
		acc_base_m += m_base / mr_base.day_entries.size()
		var mr_on: Dictionary = e_on.month_report(yr, 3)
		var mr_off: Dictionary = e_off.month_report(yr, 3)
		acc_on += float(mr_on.day_entries[14].high)
		acc_off += float(mr_off.day_entries[14].high)
		var m_on := 0.0
		var m_off := 0.0
		for de in mr_on.day_entries:
			m_on += float(de.high)
		for de in mr_off.day_entries:
			m_off += float(de.high)
		acc_on_m += m_on / mr_on.day_entries.size()
		acc_off_m += m_off / mr_off.day_entries.size()
	var mean_on := acc_on / years
	var mean_off := acc_off / years
	var mean_on_m := acc_on_m / years
	var mean_off_m := acc_off_m / years
	var mean_base_m := acc_base_m / years
	# 补偿恒等式作用在月总量：补偿开 → 月均回归「无现象基线」（基线含天空修动的气候水平）；
	# 单日只是噪声估计量（批复「check the math」针对 E[月总量]）
	_check(absf(mean_on_m - mean_base_m) < 0.6,
			"补偿开：60 年系综月均高温 %.2f 回归无现象基线 %.2f（±0.6，月总量恒等式）" % [mean_on_m, mean_base_m])
	_check(mean_off_m > mean_on_m + 0.8,
			"补偿关：现象推高月均（%.2f > 补偿开 %.2f + 0.8）——灾害不再被统计表掩盖的对立面验证" % [mean_off_m, mean_on_m])
