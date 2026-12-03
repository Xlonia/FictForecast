class_name FfvRoutes
extends RefCounted
## FFV 路线交换格式（批N 批复：SVG 即 XML，原生支持外来命名空间扩展属性——渲染器按规范
## 忽略未知属性，所以不自立 .ffv 后缀，直接用合法 .svg 承载路线网的关键帧+拓展数据）。
## 每个 <path> = 一条路线：
##   d          SVG path（地图窗归一化坐标 0..1；M/L/C/Z）
##   ffv:weight 多路径加权标号的权重
##   ffv:durs   逐顶点「到下一点」的小时数（空格分隔；末顶点占位 0，不消费）
##   ffv:devs   逐顶点「离原始点的最远距离」km（空格分隔；批O：逐时随机游走的半径上限，
##              越远阻力越大、越界强制拉回；0=该点不动）
## 无 ffv 标注的 SVG 也可导入（ann 留空 → 引擎按 speed_kmh 等速推导）。
## 引擎正典存储仍是 phenomena.json 的 routes[]（{d, weight, ann:[{dur,w}]}）；.svg 是
## 交换/资产形态（可进内容包、可被任意矢量软件预览）。

const NS_DECL := "https://github.com/Xlonia/FictForecast/ffv/1.0"


## 路线数组 → SVG 文本。
static func export_svg(routes: Array) -> String:
	var parts := PackedStringArray()
	parts.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
	parts.append("<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:ffv=\"%s\" viewBox=\"0 0 1 1\">"
			% NS_DECL)
	var k := 0
	for r in routes:
		if typeof(r) != TYPE_DICTIONARY:
			continue
		k += 1
		var ann: Array = r.get("ann", []) if typeof(r.get("ann")) == TYPE_ARRAY else []
		var durs := PackedStringArray()
		var devs := PackedStringArray()
		for a in ann:
			if typeof(a) == TYPE_DICTIONARY:
				durs.append(str(int(round(float(a.get("dur", 0.0))))))
				devs.append(str(int(round(float(a.get("w", 0.0))))))
		parts.append("\t<path id=\"route%d\" d=\"%s\" ffv:weight=\"%s\" ffv:durs=\"%s\" ffv:devs=\"%s\"/>"
				% [k, str(r.get("d", "")), "%.3f" % float(r.get("weight", 1.0)),
				" ".join(durs), " ".join(devs)])
	parts.append("</svg>")
	return "\n".join(parts)


## SVG 文本 → 路线数组（ann 与顶点数对齐；缺标注留空数组）。
static func import_svg(text: String) -> Array:
	var out: Array = []
	var parser := XMLParser.new()
	if parser.open_buffer(text.to_utf8_buffer()) != OK:
		return out
	while parser.read() != ERR_FILE_EOF:
		if parser.get_node_type() != XMLParser.NODE_ELEMENT or parser.get_node_name() != "path":
			continue
		var route := {"d": "", "weight": 1.0, "ann": []}
		var durs_raw := ""
		var devs_raw := ""
		for i in parser.get_attribute_count():
			var aname := parser.get_attribute_name(i)
			# ffv:durs / durs 都认（取冒号后的裸名）
			var bare := aname.get_slice(":", aname.get_slice_count(":") - 1) \
					if aname.contains(":") else aname
			match bare:
				"d":
					route["d"] = parser.get_attribute_value(i)
				"weight":
					route["weight"] = maxf(0.0, parser.get_attribute_value(i).to_float())
				"durs":
					durs_raw = parser.get_attribute_value(i)
				"devs":
					devs_raw = parser.get_attribute_value(i)
		if str(route["d"]).is_empty():
			continue
		if not durs_raw.is_empty() and not devs_raw.is_empty():
			var vcount: int = WeatherEngine._parse_route_verts(str(route["d"]))["verts"].size()
			var dt := durs_raw.split(" ", false)
			var dv := devs_raw.split(" ", false)
			var ann: Array = []
			for k in vcount:
				ann.append({"dur": int(dt[k]) if k < dt.size() else 0,
						"w": int(dv[k]) if k < dv.size() else 0})
			route["ann"] = ann
		out.append(route)
	return out
