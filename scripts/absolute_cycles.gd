class_name AbsoluteCycles
## 绝对周期换算（0.0.2 批C 前置，用户批复）：星期、干支日柱这类「绝对锚定」的日期折算，
## 一律从时间戳经过的天数直接取模生成，**不经自定义历法锚定**——历法规则再怎么改，
## 这些换算保持与现实一致的连续性（「不可被历法锚定的换算方法」）。
## 日期格式模板渲染也在这里（主程序时钟与偏好面板预览共用一份实现）。

const GAN := ["甲", "乙", "丙", "丁", "戊", "己", "庚", "辛", "壬", "癸"]
const ZHI := ["子", "丑", "寅", "卯", "辰", "巳", "午", "未", "申", "酉", "戌", "亥"]
const GZ_OFFSET := 17           # 甲子日校准偏移：1949-10-01（甲子日）≡ days + 17 (mod 60)
const WEEKDAY_EPOCH_OFFSET := 4  # 1970-01-01 是周四（0=周日 → 4）


## 星期（0=周日 … 6=周六）：unix 秒 → 天数取模，与任何历法规则无关。
static func weekday_from_unix(unix: int) -> int:
	return posmod(_days_from_unix(unix) + WEEKDAY_EPOCH_OFFSET, 7)


## 日柱：{index: 0..59, gan: "甲", zhi: "子", name: "甲子"}（世界通行干支纪日，日界按 UTC）。
static func ganzhi_from_unix(unix: int) -> Dictionary:
	return ganzhi_from_days(_days_from_unix(unix))


static func ganzhi_from_days(days: int) -> Dictionary:
	var i := posmod(days + GZ_OFFSET, 60)
	return {"index": i, "gan": GAN[i % 10], "zhi": ZHI[i % 12], "name": GAN[i % 10] + ZHI[i % 12]}


## proleptic 公历日期 → unix 天数（Howard Hinnant days_from_civil，整除语义与 C++ 一致）。
## 与 Time 换算在常规年份逐日对账一致（自检 23 节），但不收引擎年份上限——
## 「基准日期可以锚定很远的日期」（批复：世元 6480、负年均可）。
static func days_from_civil(year: int, month: int, day: int) -> int:
	var y := year - (1 if month <= 2 else 0)
	var era: int = (y if y >= 0 else y - 399) / 400
	var yoe := y - era * 400
	var mp := month + 9 if month <= 2 else month - 3
	var doy := (153 * mp + 2) / 5 + day - 1
	var doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
	return era * 146097 + doe - 719468


## 日期格式模板渲染（主程序时钟与偏好面板预览共用）。
## 占位符：{y}年 {m}月序 {d}日 {name}月份名 {wd}星期 {gz}日柱；{mm}/{dd} 为双零补位。
## 未知占位符原样保留（宽容口径，与 UiText 一致）。
static func format_date(fmt: String, year: int, month_i: int, day: int,
		name_text: String, wd_text: String, gz_name: String) -> String:
	var out := fmt
	out = out.replace("{name}", name_text)
	out = out.replace("{wd}", wd_text)
	out = out.replace("{gz}", gz_name)
	out = out.replace("{mm}", "%02d" % month_i)
	out = out.replace("{dd}", "%02d" % day)
	out = out.replace("{m}", str(month_i))
	out = out.replace("{d}", str(day))
	out = out.replace("{y}", str(year))
	return out


## 时间模板（批T 批复「日期/时间格式」：时间同样可配，与日期模板同级偏好）。占位符**一律带花括号**：
## {H} 24 进制时 {HH} 补零 {h12} 12 进制 {ampm} 上午/下午 {m}/{mm} 分 {s}/{ss} 秒；
## 不带花括号的文字按原样显示（探针实测：format_time("HH:mm:ss",…) 原样返回）。
## 注意先长后短替换（{mm} 先于 {m}），与 format_date 同纪律。
static func format_time(fmt: String, hour: int, minute: int, second: int, ampm_text: String) -> String:
	var h12 := hour % 12
	if h12 == 0:
		h12 = 12
	var out := fmt
	out = out.replace("{ampm}", ampm_text)
	out = out.replace("{h12}", str(h12))
	out = out.replace("{HH}", "%02d" % hour)
	out = out.replace("{mm}", "%02d" % minute)
	out = out.replace("{ss}", "%02d" % second)
	out = out.replace("{H}", str(hour))
	out = out.replace("{m}", str(minute))
	out = out.replace("{s}", str(second))
	return out


static func _days_from_unix(unix: int) -> int:
	return int(floor(float(unix) / 86400.0))


## unix 天数 → proleptic 公历日期（Hinnant 逆变换；整除语义与 C++ 一致）。
## 世界伪公历（气候基准）的绝对日换算用——天数相差叠加后的日期反推。
static func civil_from_days(z: int) -> Dictionary:
	z += 719468
	var era: int = (z if z >= 0 else z - 146096) / 146097
	var doe := z - era * 146097
	var yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
	var y := yoe + era * 400
	var doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
	var mp := (5 * doy + 2) / 153
	var dd := doy - (153 * mp + 2) / 5 + 1
	var m := mp + 3 if mp < 10 else mp - 9
	return {"y": y + (1 if m <= 2 else 0), "m": m, "d": dd}


## 公元1年1月1日起算的绝对天数（unix 天数 + 719468）——世界「天数相差」的叠加基底。
static func days_since_year_one(unix: int) -> int:
	return _days_from_unix(unix) + 719468


# —— 数字词法（批K 批复 1b：副历法下标格式；词表为数据而非界面文案）——

const _HANZI_DIGITS := ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]

## 汉字数字（1..99）：一 / 十 / 十一 / 二十 / 二十一 / 三十；越界回退阿拉伯数字。
static func hanzi_numeral(n: int) -> String:
	if n < 1 or n > 99:
		return str(n)
	if n < 10:
		return _HANZI_DIGITS[n]
	@warning_ignore("integer_division")
	var shi := n / 10
	var ge := n % 10
	var out := ""
	if shi == 1:
		out = "十"
	else:
		out = _HANZI_DIGITS[shi] + "十"
	if ge > 0:
		out += _HANZI_DIGITS[ge]
	return out


const _ROMAN_PAIRS := [["M", 1000], ["CM", 900], ["D", 500], ["CD", 400], ["C", 100],
	["XC", 90], ["L", 50], ["XL", 40], ["X", 10], ["IX", 9], ["V", 5], ["IV", 4], ["I", 1]]

## 罗马数字（1..3999，减写法）；越界回退阿拉伯数字。
static func roman_numeral(n: int) -> String:
	if n < 1 or n > 3999:
		return str(n)
	var out := ""
	var v := n
	for pair in _ROMAN_PAIRS:
		while v >= int(pair[1]):
			out += str(pair[0])
			v -= int(pair[1])
	return out
