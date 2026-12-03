class_name ClimateData
extends RefCounted
## 逐月气候表（CSV）的读取与查询。
##
## 列数不限（0.0.2 批B：12 列硬假设解除——气候列绑定世界历法的月份划分）：
##   · 键值在首列：键名, 1月值 … N月值 [, 注释]   ← m2 起 myksolonia.csv 的排布（英文语义 id + 中文注释）
##   · 键值在末列：1月值 … N月值, 键名 [, 注释]   ← 旧排布（lioepprosia.csv 等）
## 列数按行内**连续数值段**识别（数值段多长就是几个月，逐行独立；同一文件各行通常一致）。
## 首行是月份表头（数值恰为 1…N）时自动跳过；注释列自动忽略。
## 空键行（如「气候表现-*」权重）用注释列名称兜底保留。
## 数值允许带引号与首尾空白；某行月值不全时跳过并计数，不中断加载。

## 键名 → 引擎语义键。两套并列：
## · 中文键（旧版 CSV / 注释列名）
## · 英文语义 id（m2 起 Climate/*.csv 第一列，见《1122Classic0.0.1 m2意见》的数据处理规则）
const KEY_MAP := {
	"平均日均温": "mean_temp",
	"平均降水量": "precip",
	"平均日高温": "high_temp",
	"平均日低温": "low_temp",
	"气象记录高温": "record_high",
	"气象记录低温": "record_low",
	"平均日照时长": "sunshine",
	"平均降水天数": "rain_days",
	"平均降雪天数": "snow_days",
	"平均湿度": "humidity",
	"tmean": "mean_temp",
	"rmean": "precip",
	"thigh": "high_temp",
	"tlow": "low_temp",
	"trecordh": "record_high",
	"trecordl": "record_low",
	"sunlight_h": "sunshine",
	"raint": "rain_days",
	"snowt": "snow_days",
	"humidity": "humidity",
}

var city_name := ""
var source_path := ""
var monthly := {}                      # 语义键 -> PackedFloat64Array(N)——N = 该键行的月数
var extra_keys := PackedStringArray()  # 未映射的原始键（如“气候表现-*”权重），原样保留
var skipped_rows := 0


## 全表最大月数（列数口径；空表 0）。引擎按世界历法月数取值，超出为 NAN。
func months_count() -> int:
	var n := 0
	for k in monthly:
		n = maxi(n, (monthly[k] as PackedFloat64Array).size())
	return n


static func load_from_file(path: String) -> ClimateData:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	return load_from_text(f.get_as_text(), path.get_file().get_basename(), path)


## 从文本解析（m3.13：.ffw 内容包里的气候表没有真实文件路径，走这里）。
static func load_from_text(text: String, city: String, source := "") -> ClimateData:
	var data := ClimateData.new()
	data.source_path = source
	data.city_name = city
	for line in text.split("\n"):
		if line.strip_edges().is_empty():
			continue
		if not _parse_row(f_csv_line(line), data):
			data.skipped_rows += 1
	return data


## 单行 CSV 解析（带引号字段、内嵌逗号安全）——get_csv_line 的行内等价物。
static func f_csv_line(line: String) -> PackedStringArray:
	var cells := PackedStringArray()
	var cur := ""
	var in_quotes := false
	var i := 0
	var n := line.length()
	# 引号字段内的换行：当前行若引号不闭合，续接下一物理行
	while i < n:
		var ch := line[i]
		if ch == "\"":
			if in_quotes and i + 1 < n and line[i + 1] == "\"":
				cur += "\""
				i += 1
			else:
				in_quotes = not in_quotes
		elif ch == "," and not in_quotes:
			cells.append(cur)
			cur = ""
		else:
			cur += ch
		i += 1
	cells.append(cur)
	return cells


static func _parse_row(cells: PackedStringArray, data: ClimateData) -> bool:
	if cells.is_empty():
		return false
	var cleaned := PackedStringArray()
	for c in cells:
		cleaned.append(c.trim_prefix("\uFEFF").strip_edges())
	var vals := PackedFloat64Array()
	var key := ""
	var comment := ""
	if is_nan(_to_float(cleaned[0])):
		# 键在首列：键名, 1月…N月, [注释]——数值段多长就是几个月
		key = cleaned[0]
		var run := _numeric_run(cleaned, 1)
		if run == 0:
			return false
		for m in range(1, run + 1):
			vals.append(_to_float(cleaned[m]))
		comment = cleaned[run + 1] if cleaned.size() > run + 1 else ""
	else:
		# 键在末列：1月…N月, 键名, [注释]
		var run := _numeric_run(cleaned, 0)
		if run == 0 or run >= cleaned.size():
			return false
		for m in range(run):
			vals.append(_to_float(cleaned[m]))
		key = cleaned[run]
		comment = cleaned[run + 1] if cleaned.size() > run + 1 else ""
	if key == "月份" or _looks_like_month_header(vals):
		return false
	if key.is_empty():
		# 空键行（如「气候表现-*」权重行）：用注释列名称兜底保留，无注释才丢弃
		if comment.is_empty():
			return false
		key = comment
	for v in vals:
		if is_nan(v):
			return false  # 该行的月值必须齐全
	var sem: String = KEY_MAP.get(key, "")
	if sem.is_empty():
		sem = key
		if not data.extra_keys.has(key):
			data.extra_keys.append(key)
	data.monthly[sem] = vals
	return true


## 从 start 起的连续数值段长度（遇到非数值即停——注释列天然截断数值段）。
static func _numeric_run(cells: PackedStringArray, start: int) -> int:
	var n := 0
	for i in range(start, cells.size()):
		if is_nan(_to_float(cells[i])):
			break
		n += 1
	return n


static func _looks_like_month_header(vals: PackedFloat64Array) -> bool:
	if vals.size() < 1:
		return false
	for i in vals.size():
		if not is_equal_approx(vals[i], float(i + 1)):
			return false
	return true


static func _to_float(s: String) -> float:
	return s.to_float() if s.is_valid_float() else NAN


func has_key(key: String) -> bool:
	return monthly.has(key)


## 取某月的数值；month 取 1…该键行月数（N 列），越界/缺失返回 NAN。
func month_value(key: String, month: int) -> float:
	if month < 1 or not monthly.has(key):
		return NAN
	var arr: PackedFloat64Array = monthly[key]
	if month > arr.size():
		return NAN
	return arr[month - 1]


## 现象分担率（批K 气候现象实现案 §二-2，批复 §五-5：城市×月份、可编辑）——
## CSV 行键 `现象分担-<现象id>`；缺行 = 0（全背景，向后兼容）。
func phen_share(phen_id: String, month: int) -> float:
	var v := month_value("现象分担-" + phen_id, month)
	return clampf(v, 0.0, 1.0) if not is_nan(v) else 0.0


## 现象影响倍乘（批D 前约定 `气候表现-<现象id>`，本轮正式消费）；缺行 = 1.0。
func phen_sensitivity(phen_id: String, month: int) -> float:
	var v := month_value("气候表现-" + phen_id, month)
	return v if not is_nan(v) and v > 0.0 else 1.0


## 该城市声明了分担的现象 id 列表（extra_keys 扫描）。
func phen_ids() -> PackedStringArray:
	var out := PackedStringArray()
	for k in extra_keys:
		if k.begins_with("现象分担-"):
			out.append(k.trim_prefix("现象分担-"))
	return out
