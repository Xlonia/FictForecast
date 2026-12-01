class_name CalendarRules
## 自定义历法引擎（0.0.2 批A）。
##
## Worlds/<世界ID>.json 的 calendars[] 条目可携带可选 rules，定义与公历无关的
## 月份划分；缺省仍是「公历 + 锚定偏移」，完全向后兼容。结构：
##   rules = {
##     "anchor": {"y": 10226, "m": 1, "d": 1, "g": {"y": 2026, "m": 2, "d": 12}},
##       # y/m/d = 历法锚日；g = 同一刻的公历日期（缺省 = 历法编号即公历编号）
##     "months": [{"id": "m1", "days": <天数>}, …],  # 声明序 = 月序
##     "inserts": [{"after": "m6", "id": "runri", "when": "1", "days": <天数>}, …],
##       # 插入月（闰日/闰月）：插在 after 指向的月/插入月之后，声明序即排序；
##       # when 为表达式，假 → 该年缺席（days 记 0）
##   }
## <天数> 三种写法（批复：规律/不规律不分家）：
##   30                                  固定天数
##   {"seq": [29,30,…], "from": 10226}   数列：从 from 年起按年轮换，周期 = 数列长度
##                                       （from 必填——批复 2：不建议缺）
##   {"expr": "…"}                       表达式：变量 y=历法年、a=y-anchor.y、
##                                       gy=本历法年对应的公历年（g.y + a，写闰法不再
##                                       硬编码锚年）；插入月另有 i=声明序、m=年内位置
##                                       （1 起）；只允许内置函数，不绑定宿主对象（安全边界）
## 表达式实测口径（4.7.2 探针，批J 再修正）：支持 and/or/not、==、%、posmod()、int()、
## 不支持 C 式三目 ?:、布尔直接算术、多语句、分号。
## ⚠ 「值 if 条件 else 值」能解析但**求值恒取首支**（条件假也取真值分支——4.7.2 Expression
## 引擎缺陷，批J 探针实锤：`25 if 1 == 0 else 20` → 25）。置闰一律写算术式
## `base + 差 * int(条件)`（m4.7 起阳历炎月即此写法；批I 生成器两模式曾生成三元式，已改）。
## days=0（含表达式求 0 / 求值失败）→ 该月该年缺席；求值失败计 0 并报错一次，
## 不随机兜底（确定性优先）。

const _WALK_GUARD := 200000
const _NORM_MEMO_MAX := 64

static var _EXPR_VARS := PackedStringArray(["y", "a", "i", "m", "gy"])
static var _once_msgs := {}
static var _norm_memo := {}


## 校验并归一化历法规则；非法返回 {}（报错说明原因）。
## 返回深拷贝结构 anchor/g/months/inserts；表达式已预解析挂在 "_e"/"_we"；
## 另有 "_ylen"（年长缓存）与 "_mean"（周期均值，估算用），供反复换算的调用方复用。
static func normalize(src: Variant) -> Dictionary:
	if not (src is Dictionary):
		_reject("rules 必须是对象")
		return {}
	var memo_key := hash(JSON.stringify(src))
	if _norm_memo.has(memo_key):
		return _norm_memo[memo_key]
	var out := _normalize_inner(src)
	if out.is_empty():
		return {}
	if _norm_memo.size() >= _NORM_MEMO_MAX:
		_norm_memo.clear()
	_norm_memo[memo_key] = out
	return out


static func _normalize_inner(src: Variant) -> Dictionary:
	var r: Dictionary = src
	var months_in: Variant = r.get("months", null)
	if not (months_in is Array) or (months_in as Array).is_empty():
		_reject("months 必须是非空数组")
		return {}
	var out := {
		"anchor": {"y": 0, "m": 0, "d": 0},
		"g": {"y": 0, "m": 0, "d": 0},
		"months": [],
		"inserts": [],
		"_ylen": {},   # 年 -> 年长（缓存；批B 反复换算用）
		"_mean": 0.0,  # 周期均值年长（估算起点用）
	}
	var ids := {}
	for m_v in months_in:
		if not (m_v is Dictionary):
			_reject("months 条目必须是对象")
			return {}
		var m: Dictionary = m_v
		var id := str(m.get("id", ""))
		if id.is_empty() or ids.has(id):
			_reject("月份 id 空缺或重复：%s" % id)
			return {}
		var days: Variant = m.get("days", null)
		if not _spec_ok(days):
			_reject("月份 %s 的 days 非法（固定数 / {seq, from} / {expr}）" % id)
			return {}
		ids[id] = true
		(out["months"] as Array).append({"id": id, "days": _dup_spec(days)})
	# 插入月：after 必须指向已声明的 id（含更早的插入月），声明序即排序
	var ins_in: Variant = r.get("inserts", [])
	if ins_in == null:
		ins_in = []
	if not (ins_in is Array):
		_reject("inserts 必须是数组")
		return {}
	var decl := 0
	for v in ins_in:
		if not (v is Dictionary):
			_reject("inserts 条目必须是对象")
			return {}
		var ins: Dictionary = v
		var id := str(ins.get("id", ""))
		var after := str(ins.get("after", ""))
		if id.is_empty() or ids.has(id):
			_reject("插入月 id 空缺或重复：%s" % id)
			return {}
		if after.is_empty() or not ids.has(after):
			_reject("插入月 %s 的 after 指向不存在或在其之后声明的 id：%s" % [id, after])
			return {}
		var days: Variant = ins.get("days", null)
		if not _spec_ok(days):
			_reject("插入月 %s 的 days 非法" % id)
			return {}
		var when := str(ins.get("when", "1"))
		var we := Expression.new()
		if when.is_empty() or we.parse(when, _EXPR_VARS) != OK:
			_reject("插入月 %s 的 when 表达式非法" % id)
			return {}
		decl += 1
		ids[id] = true
		(out["inserts"] as Array).append({
			"after": after, "id": id, "when": when,
			"days": _dup_spec(days), "_we": we,
		})
	# 锚日：y/m/d 必填；g 缺省 = 历法编号同公历编号
	var an_v: Variant = r.get("anchor", null)
	if not (an_v is Dictionary):
		_reject("anchor 必须是对象")
		return {}
	var an: Dictionary = an_v
	if not an.has("y") or not an.has("m") or not an.has("d"):
		_reject("anchor 缺 y/m/d")
		return {}
	var ay := int(an["y"])
	var am := int(an["m"])
	var ad := int(an["d"])
	if am < 1 or am > (out["months"] as Array).size():
		_reject("anchor.m 超出月数")
		return {}
	var g_v: Variant = an.get("g", {})
	var g: Dictionary = g_v if g_v is Dictionary else {}
	var gy := int(g.get("y", ay))
	var gm := int(g.get("m", am))
	var gd := int(g.get("d", ad))
	if gm < 1 or gm > 12 or gd < 1 or gd > 31:
		_reject("anchor.g 不是合法公历日期")
		return {}
	var ay_days := _eval_days((out["months"] as Array)[am - 1]["days"], ay, 0, 0, am, int(gy))
	if ay_days <= 0 or ad < 1 or ad > ay_days:
		_reject("锚日落在缺席月或超出月长（%d 月长 %d）" % [am, ay_days])
		return {}
	out["anchor"] = {"y": ay, "m": am, "d": ad}
	out["g"] = {"y": gy, "m": gm, "d": gd}
	return out


static func is_valid(src: Variant) -> bool:
	return not normalize(src).is_empty()


## 某年完整排布：[{id, mi, insert, days}…]（mi=基准月声明序，插入月为 0）。
## days 可为 0（缺席条目保留在表内，转换时跳过）。
static func layout(rules: Dictionary, year: int) -> Array:
	if rules.is_empty() or not rules.has("months"):
		return []
	var a := year - int(rules.anchor.y)
	var gy := (int(rules.g.y) if rules.has("g") else int(rules.anchor.y)) + a
	var out: Array = []
	var mi := 0
	for m in rules.months:
		mi += 1
		out.append({
			"id": str(m.id), "mi": mi, "insert": false, "_after": "",
			"days": _eval_days(m.days, year, a, 0, mi, gy),
		})
	var decl := 0
	for ins in rules.inserts:
		decl += 1
		var pos := _insert_pos(out, str(ins.after))
		if pos < 0:
			_reject_once("插入月 after 丢失（normalize 后不应发生）：%s" % str(ins.after))
			continue
		var days := 0
		if _when_active(ins._we, year, a, decl, out.size() + 1, gy):
			days = _eval_days(ins.days, year, a, decl, out.size() + 1, gy)
		out.insert(pos + 1, {
			"id": str(ins.id), "mi": 0, "insert": true, "_after": str(ins.after),
			"days": days,
		})
	return out


## 某年实际存在的月（days>0）。
static func active_months(rules: Dictionary, year: int) -> Array:
	var out: Array = []
	for e in layout(rules, year):
		if e.days > 0:
			out.append(e)
	return out


static func days_in_year(rules: Dictionary, year: int) -> int:
	if rules.is_empty():
		return 0
	if rules.has("_ylen"):
		var yc: Dictionary = rules["_ylen"]
		if yc.has(year):
			return int(yc[year])
	var acc := 0
	for e in layout(rules, year):
		acc += e.days
	if rules.has("_ylen"):
		rules["_ylen"][year] = acc
	return acc


## y-01-01 的历法天数（相对锚日；跨历法换算/中核历种子换算用，公开包装 _year_base）。
static func year_start_day(rules: Dictionary, year: int) -> int:
	if rules.is_empty():
		return 0
	return _year_base(rules, year)


## 各基准月的理论平均天数（批J 反馈修正：精确均值而非窗口采样；中核历方差口径用；
## 插入月不计入基准月）。结果缓存在 "_mlens"。
static func month_mean_lengths(rules: Dictionary) -> Array:
	if rules.is_empty() or not rules.has("months"):
		return []
	if rules.has("_mlens"):
		return rules["_mlens"]
	var ay := int(rules.anchor.y)
	var gy0 := int(rules.g.y)
	var mi := 0
	var out: Array = []
	for m in rules.months:
		mi += 1
		out.append(_spec_mean_days(m.days, ay, gy0, mi))
	if rules.has("_mlens"):
		rules["_mlens"] = out
	return out


## 气候列（批复 1）：基准月 = 声明序；插入月 = 沿 after 链追溯到的基准月序（闰月继承
## 被插入月的气候表列）。未知 id 返回 0。与年份无关（布局定列，不随闰变化）。
static func climate_column(rules: Dictionary, id: String) -> int:
	if rules.is_empty() or not rules.has("months"):
		return 0
	var mi := 0
	for m in rules.months:
		mi += 1
		if str(m.id) == id:
			return mi
	var by_id := {}
	for ins in rules.inserts:
		by_id[str(ins.id)] = str(ins.after)
	var cur := id
	var guard := 0
	while by_id.has(cur) and guard < 100:
		cur = by_id[cur]
		guard += 1
	mi = 0
	for m in rules.months:
		mi += 1
		if str(m.id) == cur:
			return mi
	return 0


## 周期均值年长（批J 反馈修正：**各月理论平均加算**，不做窗口估算——19 年窗会因闰事件
## 恰在窗外而系统性偏斜，如 25 年闰 5 天、锚年恰在闰后的窗口就完全漏掉这次闰）。
## 固定数=值；数列=数列均值（精确）；表达式/插入月=锚年起 400 年窗求均值
## （400 整除常见置闰循环 4/25/100/400；更长循环的误差 ≤ 1/400 天/年，远小于 0.1 门槛）。
## 全零年历兜底退回实际走查。结果缓存在 "_mean"。
static func _mean_year_len(rules: Dictionary) -> float:
	if rules.has("_mean") and float(rules["_mean"]) > 0.0:
		return float(rules["_mean"])
	var ay := int(rules.anchor.y)
	var gy0 := int(rules.g.y)
	var total := 0.0
	var mi := 0
	for m in rules.months:
		mi += 1
		total += _spec_mean_days(m.days, ay, gy0, mi)
	var decl := 0
	for ins in rules.inserts:
		decl += 1
		total += _insert_mean_days(ins, ay, gy0, decl, (rules.months as Array).size() + decl)
	if total <= 0.0:
		var acc := 0
		for k in range(ay, ay + 19):
			acc += days_in_year(rules, k)
		total = acc / 19.0
		if total <= 0.0:
			total = float(maxi(1, days_in_year(rules, ay)))
	if rules.has("_mean"):
		rules["_mean"] = total
	return total


## 单条天数写法的理论平均（y 变量按锚年推进；gy = 本历法年对应的公历年）。
static func _spec_mean_days(spec: Variant, ay: int, gy0: int, mi: int) -> float:
	if spec is int:
		return float(maxi(0, spec))
	if spec is float:
		return float(maxi(0.0, spec))
	if spec is Dictionary:
		var d: Dictionary = spec
		if d.has("seq"):
			var seq: Array = d["seq"]
			if seq.is_empty():
				return 0.0
			var acc := 0.0
			for x in seq:
				acc += float(x)
			return acc / seq.size()
		if d.has("expr"):
			var acc2 := 0
			for k in 400:
				acc2 += _eval_days(d, ay + k, k, 0, mi, gy0 + k)
			return float(acc2) / 400.0
	return 0.0


## 插入月的理论平均（when 激活才计天数；i/m 变量按声明序近似，表达式罕用此二者）。
static func _insert_mean_days(ins: Dictionary, ay: int, gy0: int, decl: int, pos: int) -> float:
	var acc := 0
	for k in 400:
		var y := ay + k
		if _when_active(ins._we, y, k, decl, pos, gy0 + k):
			acc += _eval_days(ins.days, y, k, decl, pos, gy0 + k)
	return float(acc) / 400.0


## 历法日期 → 天数（锚日 = 0；非法/缺席返回 -1）。month_index 为基准月声明序（1 起）。
static func date_to_day(rules: Dictionary, year: int, month_index: int, day: int) -> int:
	if rules.is_empty() or month_index < 1 or month_index > (rules.months as Array).size():
		return -1
	var acc := 0
	var seen := 0
	for e in layout(rules, year):
		if e.insert:
			acc += e.days  # 闰日计入天数偏移，但不占月序
			continue
		seen += 1
		if seen == month_index:
			if e.days <= 0 or day < 1 or day > e.days:
				return -1
			return _year_base(rules, year) + acc + day - 1
		acc += e.days
	return -1


## 同上，但按 id 寻月（含插入月）。
static func date_to_day_id(rules: Dictionary, year: int, id: String, day: int) -> int:
	if rules.is_empty():
		return -1
	var acc := 0
	for e in layout(rules, year):
		if e.id == id:
			if e.days <= 0 or day < 1 or day > e.days:
				return -1
			return _year_base(rules, year) + acc + day - 1
		acc += e.days
	return -1


## 天数 → 历法日期 {y, mi, d, id, insert}（mi=基准月声明序，插入月 0）；
## 防御性溢出返回 {}。
static func day_to_date(rules: Dictionary, day: int) -> Dictionary:
	if rules.is_empty():
		return {}
	var ay := int(rules.anchor.y)
	var az := _anchor_zero(rules)
	var avg := _mean_year_len(rules)
	# 年长虽不均，估算后双向校正几步即收敛；守卫防全零年历死循环
	var y_est := ay + int(floor(float(day) / avg))
	var guard := 0
	while guard < _WALK_GUARD and _year_base(rules, y_est) > day:
		y_est -= 1
		guard += 1
	while guard < _WALK_GUARD and _year_base(rules, y_est + 1) <= day:
		y_est += 1
		guard += 1
	if guard >= _WALK_GUARD:
		_reject_once("day_to_date 年份走查溢出（年历可能全为 0 天）")
		return {}
	var acc := _year_base(rules, y_est)
	for e in layout(rules, y_est):
		if e.days <= 0:
			continue
		if day < acc + e.days:
			return {
				"y": y_est, "mi": e.mi, "d": day - acc + 1,
				"id": str(e.id), "insert": e.insert,
			}
		acc += e.days
	return {}


## 锚日（g）的公历 0 时 UTC 秒数。proleptic 公历算式（AbsoluteCycles.days_from_civil），
## 不收引擎年份上限——基准日期可以锚定很远的日期（批复：它只是矫正 offset 的系数）。
static func anchor_unix(rules: Dictionary) -> int:
	var g: Dictionary = rules.g
	return AbsoluteCycles.days_from_civil(int(g.y), int(g.m), int(g.d)) * 86400


## 公历 unix 秒 → 天数（跨锚日前的负数合法）。
static func day_from_unix(rules: Dictionary, unix: int) -> int:
	return int(floor(float(unix - anchor_unix(rules)) / 86400.0))


static func unix_from_day(rules: Dictionary, day: int) -> int:
	return anchor_unix(rules) + day * 86400


## 星期：从锚日公历星期顺推 day 天（0=周日 … 6=周六）。星期名自定义悬置未决。
static func weekday_of(rules: Dictionary, day: int) -> int:
	var g: Dictionary = rules.g
	return posmod(_sakamoto(int(g.y), int(g.m), int(g.d)) + day, 7)


static func _sakamoto(year: int, month: int, day: int) -> int:
	const T := [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4]
	var y := year - (1 if month < 3 else 0)
	@warning_ignore("integer_division")
	return posmod(y + y / 4 - y / 100 + y / 400 + T[month - 1] + day, 7)


# —— 内部 ——

## days 写法校验（固定数 / {seq, from} / {expr}；表达式此处只查解析）。
static func _spec_ok(days: Variant) -> bool:
	if days is int:
		return days >= 0
	if days is float:
		var f := float(days)
		return is_finite(f) and f >= 0.0 and is_equal_approx(f, roundf(f))
	if days is Dictionary:
		var d: Dictionary = days
		if d.has("seq"):
			if not d.has("from"):  # 批复：from 不建议缺
				return false
			var seq_v: Variant = d.get("seq", null)
			if not (seq_v is Array) or (seq_v as Array).is_empty():
				return false
			var fv: Variant = d["from"]
			if typeof(fv) != TYPE_INT and typeof(fv) != TYPE_FLOAT:
				return false
			for x in seq_v:
				if typeof(x) == TYPE_INT:
					if x < 0:
						return false
				elif typeof(x) == TYPE_FLOAT:
					var xf := float(x)
					if not is_finite(xf) or xf < 0.0 or not is_equal_approx(xf, roundf(xf)):
						return false
				else:
					return false
			return true
		if d.has("expr"):
			var s := str(d.get("expr", ""))
			if s.is_empty():
				return false
			var e := Expression.new()
			return e.parse(s, _EXPR_VARS) == OK
	return false


## 深拷贝 days 写法；表达式预解析挂 "_e"（normalized 结构只在进程内使用，不落盘）。
static func _dup_spec(days: Variant) -> Variant:
	if days is Dictionary:
		var d: Dictionary = (days as Dictionary).duplicate(true)
		if d.has("expr"):
			var e := Expression.new()
			e.parse(str(d["expr"]), _EXPR_VARS)  # _spec_ok 已查过
			d["_e"] = e
		return d
	return days


## 天数求值：固定数 / 数列（posmod 周期轮换）/ 表达式（无宿主对象；变量 y/a/i/m/gy）。
static func _eval_days(spec: Variant, y: int, a: int, i: int, m: int, gy: int) -> int:
	if spec is int:
		return maxi(0, spec)
	if spec is float:
		return maxi(0, int(round(float(spec))))
	if spec is Dictionary:
		var d: Dictionary = spec
		if d.has("seq"):
			var seq: Array = d["seq"]
			if seq.is_empty():
				return 0
			var from := int(d.get("from", 0))
			return maxi(0, int(seq[posmod(y - from, seq.size())]))
		if d.has("expr"):
			var e: Expression = d.get("_e")
			if e == null:
				e = Expression.new()
				if e.parse(str(d["expr"]), _EXPR_VARS) != OK:
					return 0
				d["_e"] = e
			var v: Variant = e.execute([y, a, i, m, gy], null, false)
			if e.has_execute_failed():
				_reject_once("表达式求值失败（计 0）：%s" % str(d["expr"]))
				return 0
			return _as_day_count(v)
	return 0


static func _as_day_count(v: Variant) -> int:
	match typeof(v):
		TYPE_INT:
			return maxi(0, v)
		TYPE_FLOAT:
			var f := float(v)
			if not is_finite(f):
				return 0
			return maxi(0, int(round(f)))
		TYPE_BOOL:
			return 1 if v else 0
	return 0


## 插入月落点：after 指向的条目之后；若前面已插过同 after 的插入月，顺延到其后再插
## （同锚连续插入保持声明序）。
static func _insert_pos(out: Array, after: String) -> int:
	var pos := -1
	for k in out.size():
		if str(out[k].id) == after:
			pos = k
			break
	if pos < 0:
		return -1
	var j := pos + 1
	while j < out.size() and out[j].insert and str(out[j]._after) == after:
		pos = j
		j += 1
	return pos


static func _when_active(e: Expression, y: int, a: int, i: int, m: int, gy: int) -> bool:
	var v: Variant = e.execute([y, a, i, m, gy], null, false)
	if e.has_execute_failed():
		return false
	match typeof(v):
		TYPE_BOOL:
			return v
		TYPE_INT:
			return v != 0
		TYPE_FLOAT:
			return not is_zero_approx(float(v))
	return false


## y-01-01 相对锚年锚年原点的累计天数（锚年前为负）；守卫防全零年历。
static func _year_offset(rules: Dictionary, y: int) -> int:
	var ay := int(rules.anchor.y)
	var acc := 0
	var k := ay
	var guard := 0
	while k < y:
		acc += days_in_year(rules, k)
		k += 1
		guard += 1
		if guard > _WALK_GUARD:
			_reject_once("年份走查溢出（向前）")
			return acc
	k = ay - 1
	while k >= y:
		acc -= days_in_year(rules, k)
		k -= 1
		guard += 1
		if guard > _WALK_GUARD:
			_reject_once("年份走查溢出（向后）")
			return acc
	return acc


## 锚日之前（同年内）已有多少天：锚月前各月实长（含插入月）+ 锚日 -1。
static func _anchor_zero(rules: Dictionary) -> int:
	var acc := 0
	var seen := 0
	for e in layout(rules, int(rules.anchor.y)):
		if e.insert:
			acc += e.days
			continue
		seen += 1
		if seen >= int(rules.anchor.m):
			break
		acc += e.days
	return acc + int(rules.anchor.d) - 1


## y-01-01 相对锚日的天数（锚日 = 0）。
static func _year_base(rules: Dictionary, y: int) -> int:
	var ay := int(rules.anchor.y)
	return _year_offset(rules, y) - _year_offset(rules, ay) - _anchor_zero(rules)


static func _reject(msg: String) -> void:
	push_error("CalendarRules: " + msg)


static func _reject_once(msg: String) -> void:
	if _once_msgs.has(msg):
		return
	_once_msgs[msg] = true
	push_error("CalendarRules: " + msg)
