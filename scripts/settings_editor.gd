extends Control
## 设置编辑器：按《幻想气象局.md》的「世界设置 / 城市设置 / 自定义语言」骨架，
## 以表单方式修改 JSON（世界/城市/语言定义）与 YAML（本地化）。
##
## 运行形态与 THX 系列一致：本场景根节点是普通 Control，由批处理/主程序以
## **独立进程**启动（godot --path <工程> res://scenes/editor.tscn），
## 整窗即编辑器，可拖动/缩放/关闭，与游戏主程序互不影响；
## 主程序退出前会先确认，再击杀自己拉起的编辑器进程。
##
## 文档与草稿（m3 草稿快照 + m3.8 批复）：
##   · 每份文档打开时记一份磁盘快照；内容与快照不同 = 未保存改动。
##   · 切换选择时，未保存的改动进“暂存区”而不是丢弃；切回来原样还在；「保存全部」一并落盘。
##   · 未保存的改动每半秒落到 user://editor_drafts/（开发期可用 FF_DRAFT_DIR 重定向）；
##     被强杀 / 崩溃后，下次启动询问是否恢复。
##   · 「地图」页给城市定点是“点击即存”，并一并保存它所依赖的世界地图配置。
## 城市坐标锚定（m3.8 批复）：城市默认锚定参考图上的位置（anchor = map），
## 调整 0° 经线 / 赤道 / 投影时不跑位，经纬度由地图配置换算；输入框旁的「经纬度锁定」
## 可以改回“以经纬度为准”（anchor = latlong）。
## 界面语言跟随软件偏好（UiText）；「本地化」页可把界面语言切到正在编辑的语言。

const ANCHOR_LATLONG := "latlong"
const ANCHOR_MAP := "map"
const FMT_ID_NAME := "%s（%s）"

# 地图画布配色
const MAP_BLANK_OUT := Color(0.045, 0.06, 0.095)   # 参考图上下缘之外
const MAP_BLANK_IN := Color(0.10, 0.12, 0.17)      # 图带里没有参考图的经度（空位）
const MAP_GRID := Color(1, 1, 1, 0.32)
const MAP_HANDLE := Color(1.0, 0.72, 0.3)          # 0° 经线 / 赤道 / 当前城市
const MAP_CITY := Color(0.55, 0.8, 1.0)            # 锚定在图上位置的城市
const MAP_LOCKED := Color(0.78, 0.86, 0.94)        # 经纬度锁定的城市
const MAP_HANDLE_RADIUS := 7.0                     # 0° 经线 / 赤道的抓取半径（像素）
const MAP_CITY_RADIUS := 11.0                      # 城市标记的抓取半径（像素）
const MAP_ZOOM_MAX := 40.0

var world_ids: Array[String] = []
var city_ids: Array[String] = []
var current_world_id := ""
var current_world := {}
var current_city_id := ""
var current_city := {}
var _zh_data := {}        # zh.yaml：显示名基准表（主界面显示名来源）
var _loc_lang := "zh"     # 本地化页当前语言
var _loc_lang_data := {}  # 当前语言文件数据（语言 = zh 时就是 _zh_data 这一份）
var _loc_def := {}        # 当前语言的语言定义（Localization/<语言>.json：name / font）
var _snapshots := {}      # 磁盘快照：文档 key → 打开时的磁盘数据
var _stash := {}          # 暂存区：文档 key → 切换前未保存的数据
var _pending_recovery: Array = []   # 启动时装入暂存区、等待用户确认的草稿
var _suspend_stash := false         # 放弃恢复 / 放弃本页改动时置真：重选文档不进暂存区
var _draft_hash := {}               # 文档 key → 已写盘草稿的哈希（内容没变不重复写）
var _status_text := ""
var _close_dialog: ConfirmationDialog
var _close_discard_btn: Button   # “不保存退出”（AcceptDialog 的自定义按钮，留引用才能随时改文字）
var _recover_dialog: ConfirmationDialog
var _recover_discard_btn: Button
var _dirty_timer: Timer
var _prefs_ui_lang := "zh"          # 上次应用的界面语言（回到窗口时对齐用）
var _form_syncing := false          # 表单回填期间屏蔽控件回写

@onready var tabs: TabContainer = $Root/Column/Tabs
@onready var status_label: Label = $Root/Column/Bottom/StatusLabel
@onready var save_btn: Button = $Root/Column/Bottom/SaveBtn
@onready var save_all_btn: Button = $Root/Column/Bottom/SaveAllBtn
@onready var revert_btn: Button = $Root/Column/Bottom/RevertBtn

# —— 世界页 ——
@onready var world_pick: OptionButton = $Root/Column/Tabs/WorldTab/Top/WorldPick
@onready var new_id_edit: LineEdit = $Root/Column/Tabs/WorldTab/Top/NewId
@onready var new_btn: Button = $Root/Column/Tabs/WorldTab/Top/NewBtn
@onready var seed_edit: LineEdit = $Root/Column/Tabs/WorldTab/Form/SeedRow/SeedEdit
@onready var time_rows: VBoxContainer = $Root/Column/Tabs/WorldTab/Form/TimeSection/Rows
@onready var time_add_btn: Button = $Root/Column/Tabs/WorldTab/Form/TimeSection/AddBtn
@onready var core_pick: OptionButton = $Root/Column/Tabs/WorldTab/Form/CoreRow/CorePick
@onready var orbital_spin: SpinBox = $Root/Column/Tabs/WorldTab/Form/OrbitRow/OrbitalSpin
@onready var rotation_spin: SpinBox = $Root/Column/Tabs/WorldTab/Form/OrbitRow/RotationSpin
@onready var solar_label: Label = $Root/Column/Tabs/WorldTab/Form/OrbitRow/SolarLabel

# —— 城市页 ——
@onready var city_pick: OptionButton = $Root/Column/Tabs/CityTab/Top/CityPick
@onready var city_export_btn: Button = $Root/Column/Tabs/CityTab/Top/ExportBtn
@onready var ffw_export_btn: Button = $Root/Column/Tabs/CityTab/Top/FfwExportBtn
@onready var ffw_import_btn: Button = $Root/Column/Tabs/CityTab/Top/FfwImportBtn
@onready var world_ref_pick: OptionButton = $Root/Column/Tabs/CityTab/Scroll/Form/WorldRow/WorldRefPick
@onready var name_edit: LineEdit = $Root/Column/Tabs/CityTab/Scroll/Form/NameRow/NameEdit
@onready var long_spin: SpinBox = $Root/Column/Tabs/CityTab/Scroll/Form/GeoRow/LongSpin
@onready var lati_spin: SpinBox = $Root/Column/Tabs/CityTab/Scroll/Form/GeoRow/LatiSpin
@onready var alti_spin: SpinBox = $Root/Column/Tabs/CityTab/Scroll/Form/GeoRow/AltiSpin
@onready var anchor_btn: Button = $Root/Column/Tabs/CityTab/Scroll/Form/GeoRow/AnchorBtn
@onready var timez_spin: SpinBox = $Root/Column/Tabs/CityTab/Scroll/Form/TimeZoneRow/TimezSpin
@onready var times_pick: OptionButton = $Root/Column/Tabs/CityTab/Scroll/Form/SystemRow/TimesPick
@onready var calendar_pick: OptionButton = $Root/Column/Tabs/CityTab/Scroll/Form/SystemRow/CalendarPick
@onready var wall_rows: VBoxContainer = $Root/Column/Tabs/CityTab/Scroll/Form/WallSection/Rows
@onready var wall_add_btn: Button = $Root/Column/Tabs/CityTab/Scroll/Form/WallSection/AddBtn
@onready var effect_rows: VBoxContainer = $Root/Column/Tabs/CityTab/Scroll/Form/EffectSection/Rows
@onready var effect_add_btn: Button = $Root/Column/Tabs/CityTab/Scroll/Form/EffectSection/AddBtn
@onready var alt_pick: OptionButton = $Root/Column/Tabs/CityTab/Scroll/Form/SystemRow/AltPick
@onready var alt_sub_pick: OptionButton = $Root/Column/Tabs/CityTab/Scroll/Form/AltSubRow/AltSubPick
@onready var stab_spin: SpinBox = $Root/Column/Tabs/CityTab/Scroll/Form/PhenRow/StabSpin
@onready var phen_smooth_spin: SpinBox = $Root/Column/Tabs/CityTab/Scroll/Form/PhenRow/PhenSmoothSpin
@onready var w_blend_spin: SpinBox = $Root/Column/Tabs/WorldTab/Form/ParamSection/Grid/WBlendSpin
@onready var fest_boxes: VBoxContainer = $Root/Column/Tabs/CityTab/Scroll/Form/FestSection/Boxes

# —— 历法页（批C：历法定义在世界、城市只引用；专有标签页）——
@onready var cal_world_pick: OptionButton = $Root/Column/Tabs/CalTab/CalTop/CalWorldPick
@onready var cal_entry_pick: OptionButton = $Root/Column/Tabs/CalTab/CalTop/CalEntryPick
@onready var cal_add_btn: Button = $Root/Column/Tabs/CalTab/CalTop/CalAddBtn
@onready var cal_del_btn: Button = $Root/Column/Tabs/CalTab/CalTop/CalDelBtn
@onready var cal_id_edit: LineEdit = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalIdRow/CalIdEdit
@onready var cal_kind_pick: OptionButton = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalKindRow/CalKindPick
@onready var cal_offset_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalOffsetRow/CalOffsetSpin
@onready var cal_ay_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalAnchorRow/CalAySpin
@onready var cal_am_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalAnchorRow/CalAmSpin
@onready var cal_ad_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalAnchorRow/CalAdSpin
@onready var cal_gy_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalAnchorRow/CalGySpin
@onready var cal_gm_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalAnchorRow/CalGmSpin
@onready var cal_gd_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalAnchorRow/CalGdSpin
@onready var cal_month_rows: VBoxContainer = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalMonthsSection/Rows
@onready var cal_month_add: Button = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalMonthsSection/AddBtn
@onready var cal_insert_rows: VBoxContainer = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalInsertsSection/Rows
@onready var cal_insert_add: Button = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalInsertsSection/AddBtn
@onready var cal_validity: Label = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalValidity
@onready var cal_offset_row: HBoxContainer = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalOffsetRow
@onready var cal_anchor_row: HBoxContainer = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalAnchorRow
@onready var cal_months_section: VBoxContainer = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalMonthsSection
@onready var cal_inserts_section: VBoxContainer = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalInsertsSection

# —— 节日页（批C：列表定义在世界，城市多选分配——香港双节日模式）——
@onready var fest_world_pick: OptionButton = $Root/Column/Tabs/FestTab/FestTop/FestWorldPick
@onready var fest_list_pick: OptionButton = $Root/Column/Tabs/FestTab/FestTop/FestListPick
@onready var fest_add_btn: Button = $Root/Column/Tabs/FestTab/FestTop/FestAddBtn
@onready var fest_del_btn: Button = $Root/Column/Tabs/FestTab/FestTop/FestDelBtn
@onready var fest_list_id_edit: LineEdit = $Root/Column/Tabs/FestTab/FestScroll/FestForm/FestListIdRow/FestListIdEdit
@onready var fest_entry_rows: VBoxContainer = $Root/Column/Tabs/FestTab/FestScroll/FestForm/FestEntrySection/Rows
@onready var fest_entry_add: Button = $Root/Column/Tabs/FestTab/FestScroll/FestForm/FestEntrySection/AddBtn

# —— 势力页（批D 前置：世界持定义、势力持分配模板、城市持覆盖）——
@onready var fac_world_pick: OptionButton = $Root/Column/Tabs/FacTab/FacTop/FacWorldPick
@onready var fac_pick: OptionButton = $Root/Column/Tabs/FacTab/FacTop/FacPick
@onready var fac_add_btn: Button = $Root/Column/Tabs/FacTab/FacTop/FacAddBtn
@onready var fac_del_btn: Button = $Root/Column/Tabs/FacTab/FacTop/FacDelBtn
@onready var fac_id_edit: LineEdit = $Root/Column/Tabs/FacTab/FacScroll/FacForm/FacIdRow/FacIdEdit
@onready var fac_cal_pick: OptionButton = $Root/Column/Tabs/FacTab/FacScroll/FacForm/FacCalRow/FacCalPick
@onready var fac_alt_pick: OptionButton = $Root/Column/Tabs/FacTab/FacScroll/FacForm/FacCalRow/FacAltPick
@onready var fac_fest_boxes: VBoxContainer = $Root/Column/Tabs/FacTab/FacScroll/FacForm/FacFestSection/Boxes
@onready var fac_city_boxes: VBoxContainer = $Root/Column/Tabs/FacTab/FacScroll/FacForm/FacCitiesSection/Boxes
@onready var fac_apply_btn: Button = $Root/Column/Tabs/FacTab/FacScroll/FacForm/FacApplyBtn
@onready var world_rename_btn: Button = $Root/Column/Tabs/WorldTab/Top/WorldRenameBtn
@onready var city_rename_btn: Button = $Root/Column/Tabs/CityTab/Top/CityRenameBtn
@onready var cal_rename_btn: Button = $Root/Column/Tabs/CalTab/CalTop/CalRenameBtn
@onready var fest_rename_btn: Button = $Root/Column/Tabs/FestTab/FestTop/FestRenameBtn
@onready var fac_rename_btn: Button = $Root/Column/Tabs/FacTab/FacTop/FacRenameBtn
@onready var cal_base_check: CheckBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalBaseRow/CalBaseCheck
@onready var cal_core_check: CheckBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalBaseRow/CalCoreCheck
@onready var res_world_pick: OptionButton = $Root/Column/Tabs/ResTab/ResTop/ResWorldPick
@onready var res_refresh_btn: Button = $Root/Column/Tabs/ResTab/ResTop/ResRefreshBtn
@onready var res_rows: VBoxContainer = $Root/Column/Tabs/ResTab/ResScroll/ResRows
@onready var climate_base_pick: OptionButton = $Root/Column/Tabs/WorldTab/Form/ClimateBaseRow/ClimateBasePick
@onready var cal_base_row: HBoxContainer = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalBaseRow
@onready var cal_gen_target_pick: OptionButton = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenTargetRow/GenTargetPick
@onready var cal_gen_mode_pick: OptionButton = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenModeRow/GenModePick
@onready var cal_gen_fixed_row: HBoxContainer = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenFixedRow
@onready var cal_gen_fixed_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenFixedRow/GenFixedSpin
@onready var cal_gen_leap_row: HBoxContainer = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenLeapRow
@onready var cal_gen_leap_x_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenLeapRow/GenLeapXSpin
@onready var cal_gen_leap_y_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenLeapRow/GenLeapYSpin
@onready var cal_gen_cyc_row: HBoxContainer = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenCycRow
@onready var cal_gen_cyc_from_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenCycRow/GenCycFromSpin
@onready var cal_gen_cyc_n_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenCycRow/GenCycNSpin
@onready var cal_gen_cyc_x_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenCycRow/GenCycXSpin
@onready var cal_gen_cyc_y_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenCycRow/GenCycYSpin
@onready var cal_gen_seq_row: HBoxContainer = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenSeqRow
@onready var cal_gen_seq_from_spin: SpinBox = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenSeqRow/GenSeqFromSpin
@onready var cal_gen_seq_edit: LineEdit = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenSeqRow/GenSeqEdit
@onready var cal_gen_expr_row: HBoxContainer = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenExprRow
@onready var cal_gen_expr_edit: LineEdit = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenExprRow/GenExprEdit
@onready var cal_gen_apply_btn: Button = $Root/Column/Tabs/CalTab/CalScroll/CalForm/CalGenSection/GenApplyBtn

# —— 地图页：参考图 + 投影 + 经纬范围（挂在当前世界文档上）；城市定点（点击即存）——
@onready var map_world_pick: OptionButton = $Root/Column/Tabs/MapTab/MapTop/MapWorldPick
@onready var map_city_pick: OptionButton = $Root/Column/Tabs/MapTab/MapTop/MapCityPick
@onready var map_load_btn: Button = $Root/Column/Tabs/MapTab/MapTop/MapLoadBtn
@onready var map_import_check: CheckBox = $Root/Column/Tabs/MapTab/MapTop/MapImportCheck
@onready var map_proj_pick: OptionButton = $Root/Column/Tabs/MapTab/MapCfg/MapProjPick
@onready var map_lat_top_spin: SpinBox = $Root/Column/Tabs/MapTab/MapCfg/MapLatTopSpin
@onready var map_lat_bottom_spin: SpinBox = $Root/Column/Tabs/MapTab/MapCfg/MapLatBottomSpin
@onready var map_aspect_btn: Button = $Root/Column/Tabs/MapTab/MapCfg/MapAspectBtn
@onready var map_equator_btn: Button = $Root/Column/Tabs/MapTab/MapCfg/MapEquatorBtn
@onready var map_center_spin: SpinBox = $Root/Column/Tabs/MapTab/MapLon/MapCenterSpin
@onready var map_pick_zero_btn: Button = $Root/Column/Tabs/MapTab/MapLon/MapPickZeroBtn
@onready var map_span_spin: SpinBox = $Root/Column/Tabs/MapTab/MapLon/MapSpanSpin
@onready var map_reset_btn: Button = $Root/Column/Tabs/MapTab/MapLon/MapResetBtn
@onready var map_readout: Label = $Root/Column/Tabs/MapTab/MapReadout
@onready var map_view: Control = $Root/Column/Tabs/MapTab/MapView

var map_texture: Texture2D = null
var map_city_id := ""
var _map_tex_path := ""      # 已加载的参考图路径（路径没变就不重复读盘）
var _map_import_copy := true # 导入参考图时复制到工程 Maps/<世界>/（软件偏好，分享包友好）
var _lock_owned := false     # 单实例锁归本进程持有（退出时释放）
var _lock_dialog: AcceptDialog
var _rename_dialog: AcceptDialog   # 重命名（引用同步，批D 批复）
var _rename_edit: LineEdit
var _rename_kind := ""       # world | city | calendar | felist | faction
var _rename_old := ""
var _map_cities := {}        # 当前世界下的城市：id → 磁盘数据（_refresh_map_cities 时刷新）
var _map_syncing := false    # 控件回填期间屏蔽 value_changed 回写
var _map_dialog: FileDialog
var _ffv_export_dialog: FileDialog  # 路线 SVG 导出（FFV：外来命名空间承载关键帧+拓展数据）
var _ffv_import_dialog: FileDialog
var _map_hover_ll := Vector2.ZERO   # 鼠标处经纬度（x=纬度 y=经度）
var _map_hover_in := false          # 鼠标是否在参考图上下缘之间
var _map_pan := Vector2.ZERO        # 视图中心相对图片中心的偏移（图片归一化单位）
var _map_zoom := 1.0                # 相对“适配视图”的放大倍率
var _map_pick := ""                 # 点选模式："" | prime（0° 经线）| equator（赤道）
var _map_tool := "select"           # 批U 工具模式："select"（选择/拖动编辑）| "pen"（钢笔）
var _geo_sel := -1                  # 选中锚下标（控制柄只画在选中锚上——PS 口径）
var _map_mouse_px := Vector2(-1, -1)  # 画布内鼠标像素（钢笔预览/闭合圈用；-1=画布外）
var _map_city_edit := false         # 批W：城市定位勾选（默认关——勾选后才可选中/拖动城市）
var _map_shape_grab_mouse_val := Vector2.ZERO  # Ctrl 整体移动：按下时鼠标处值
var _map_shape_start_anchors: Array = []       # Ctrl 整体移动：按下时全部锚（深拷贝）
var _map_drag := ""                 # 拖动中："" | pan | prime | equator | city | pen | ghandle
var _map_drag_grab := Vector2.ZERO  # 平移：按下位置
var _map_drag_start := Vector2.ZERO # 平移：按下时的 _map_pan
var _map_drag_base := Vector2.ZERO  # 平移：按下时的图片显示尺寸
var _map_drag_moved := 0.0          # 平移：累计位移（小于阈值算点击）
var _map_drag_center := 0.0         # 拖 0° 经线：未取整的中央经线
var _map_layer_phen := false        # 现象层（路线网）编辑开
var _map_layer_fac := false         # 因子层（几何形状）编辑开
var _map_mphen := -1                # 图层选中的现象下标（现象页世界文档）
var _map_mroute := -1               # 选中路线下标
var _map_mfac := -1                 # 选中因子下标
var _map_drag_node := ""            # 拖拽中节点："p:ri:vi" | "f:vi" | ""
var _map_drag_pt := Vector2.ZERO    # 拖拽中的节点值（路线=归一化 x,y；因子=经度,纬度）
var _map_drag_uv_off := Vector2.ZERO  # 抓取偏移（按下时节点与鼠标的 uv 差，防跳）
var _svg_drag_pt := Vector2.ZERO      # SVG 资产节点拖拽中的值（随空间）
var _svg_drag_anchor := Vector2.ZERO  # km 空间的锚（按下时视图中心经纬）
var _map_drag_lon := 0.0            # 拖 0° 经线：上一帧鼠标处的经度
var _map_drag_window := {}          # 拖赤道：按下时的纬度窗口（比例尺基准）
var _map_drag_city := ""            # 拖城市标记
var _map_drag_uv := Vector2.ZERO    # 拖城市标记：当前图上位置
var _map_drag_offset := Vector2.ZERO

# —— 本地化页 ——
@onready var loc_lang_pick: OptionButton = $Root/Column/Tabs/LocTab/LocTop/LangPick
@onready var loc_new_lang_edit: LineEdit = $Root/Column/Tabs/LocTab/LocTop/NewLangEdit
@onready var loc_new_lang_btn: Button = $Root/Column/Tabs/LocTab/LocTop/NewLangBtn
@onready var loc_use_btn: Button = $Root/Column/Tabs/LocTab/LocTop/UseBtn
@onready var loc_import_btn: Button = $Root/Column/Tabs/LocTab/LocTop/ImportBtn
@onready var loc_name_edit: LineEdit = $Root/Column/Tabs/LocTab/LocDef/NameRow/NameEdit
@onready var loc_font_edit: LineEdit = $Root/Column/Tabs/LocTab/LocDef/FontRow/FontEdit
@onready var loc_font_btn: Button = $Root/Column/Tabs/LocTab/LocDef/FontRow/FontBtn
@onready var loc_preview: Label = $Root/Column/Tabs/LocTab/LocDef/Preview
@onready var loc_rows: VBoxContainer = $Root/Column/Tabs/LocTab/LocScroll/LocRows
@onready var loc_group_edit: LineEdit = $Root/Column/Tabs/LocTab/LocAdd/LocGroupEdit
@onready var loc_key_edit: LineEdit = $Root/Column/Tabs/LocTab/LocAdd/LocKeyEdit
@onready var loc_value_edit: LineEdit = $Root/Column/Tabs/LocTab/LocAdd/LocValueEdit
@onready var loc_add_btn: Button = $Root/Column/Tabs/LocTab/LocAdd/LocAddBtn
var _font_dialog: FileDialog
var _export_dialog: FileDialog
var _ffw_export_dialog: FileDialog   # 导出 .ffw 内容包（保存文件模式）
var _ffw_import_dialog: FileDialog   # 导入 .ffw 内容包（拷进 data/ffmods/）

# —— 世界页参数（m2：波动/现象分布；m2.1 批复隐藏两项超前参数，见下方注释）——
# [m2.1 隐藏·下版本可能启用] 日照/昼夜模型实装时恢复这两个控件（tscn 中也已注释）
# @onready var w_axial_spin: SpinBox = $Root/Column/Tabs/WorldTab/Form/ParamSection/Grid/WAxialSpin
# @onready var w_day_hours_spin: SpinBox = $Root/Column/Tabs/WorldTab/Form/ParamSection/Grid/WDayHoursSpin
@onready var w_temp_sigma_spin: SpinBox = $Root/Column/Tabs/WorldTab/Form/ParamSection/Grid/WTempSigmaSpin
@onready var w_smooth_spin: SpinBox = $Root/Column/Tabs/WorldTab/Form/ParamSection/Grid/WSmoothSpin
@onready var w_total_spin: SpinBox = $Root/Column/Tabs/WorldTab/Form/ParamSection/Grid/WTotalSpin
@onready var w_spread_spin: SpinBox = $Root/Column/Tabs/WorldTab/Form/ParamSection/Grid/WSpreadSpin
@onready var w_comp_spin: SpinBox = $Root/Column/Tabs/WorldTab/Form/ParamSection/Grid/WCompSpin

# —— 现象页 ——
@onready var phen_world_pick: OptionButton = $Root/Column/Tabs/PhenTab/PhenTop/PhenWorldPick
@onready var phen_pick: OptionButton = $Root/Column/Tabs/PhenTab/PhenTop/PhenPick
@onready var phen_new_id: LineEdit = $Root/Column/Tabs/PhenTab/PhenTop/PhenNewId
@onready var phen_new_btn: Button = $Root/Column/Tabs/PhenTab/PhenTop/PhenNewBtn
@onready var phen_trial_btn: Button = $Root/Column/Tabs/PhenTab/PhenTop/PhenTrialBtn
@onready var phen_del_btn: Button = $Root/Column/Tabs/PhenTab/PhenTop/PhenDelBtn
@onready var phen_name_edit: LineEdit = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/PhenNameRow/PhenNameEdit
@onready var phen_scale_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/ScaleRow/PhenScaleSpin
@onready var phen_speed_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/ScaleRow/PhenSpeedSpin
@onready var phen_shape_type_pick: OptionButton = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/ShapeRow/PhenShapeTypePick
@onready var phen_axis_a_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/ShapeRow/PhenAxisASpin
@onready var phen_axis_b_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/ShapeRow/PhenAxisBSpin
@onready var phen_th_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/TempRulesRow/PhenTHSpin
@onready var phen_tl_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/TempRulesRow/PhenTLSpin
@onready var phen_rb_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/RainRulesRow/PhenRBSpin
@onready var phen_cd_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/RainRulesRow/PhenCDSpin
@onready var phen_dur_min_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/DurRow/PhenDurMinSpin
@onready var phen_dur_max_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/DurRow/PhenDurMaxSpin
@onready var phen_lat_min_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/OriginSection/OriginRow1/PhenLatMinSpin
@onready var phen_lat_max_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/OriginSection/OriginRow1/PhenLatMaxSpin
@onready var phen_where_pick: OptionButton = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/OriginSection/OriginRow1/PhenWherePick
@onready var phen_season_a_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/OriginSection/OriginRow2/PhenSeasonASpin
@onready var phen_season_b_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/OriginSection/OriginRow2/PhenSeasonBSpin
@onready var phen_p_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/OriginSection/OriginRow2/PhenPSpin
@onready var phen_attack_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/LifeSection/LifeSpins/PhenAttackSpin
@onready var phen_decay_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/LifeSection/LifeSpins/PhenDecaySpin
@onready var phen_sus_lvl_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/LifeSection/LifeSpins/PhenSusLvlSpin
@onready var phen_release_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/LifeSection/LifeSpins/PhenReleaseSpin
@onready var route_info_label: Label = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/RouteInfoSection/RouteInfoLabel
@onready var phen_shape_rand_spin: SpinBox = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/ShapeRandRow/PhenShapeRandSpin
@onready var phen_shape_asset_pick: OptionButton = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/ShapeRandRow/PhenShapeAssetPick
@onready var ffv_import_btn: Button = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/RouteInfoSection/RouteBtnRow/FfvImportBtn
@onready var ffv_export_btn: Button = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/RouteInfoSection/RouteBtnRow/FfvExportBtn
@onready var clim_city_pick: OptionButton = $Root/Column/Tabs/ClimTab/ClimTop/ClimCityPick
@onready var clim_add_btn: Button = $Root/Column/Tabs/ClimTab/ClimTop/ClimAddBtn
@onready var clim_save_btn: Button = $Root/Column/Tabs/ClimTab/ClimTop/ClimSaveBtn
@onready var clim_rows: VBoxContainer = $Root/Column/Tabs/ClimTab/ClimScroll/ClimRows
@onready var gf_rows: VBoxContainer = $Root/Column/Tabs/WorldTab/Form/GeoFactorSection/GFRows
@onready var gf_add_btn: Button = $Root/Column/Tabs/WorldTab/Form/GeoFactorSection/GFAddBtn
@onready var gf_save_btn: Button = $Root/Column/Tabs/WorldTab/Form/GeoFactorSection/GFSaveBtn
@onready var map_svg_layer_check: CheckBox = $Root/Column/Tabs/MapTab/MapLayerRow/MapSvgLayerCheck
@onready var map_svg_space_pick: OptionButton = $Root/Column/Tabs/MapTab/MapLayerRow/MapSvgSpacePick
@onready var map_svg_pick: OptionButton = $Root/Column/Tabs/MapTab/MapLayerRow/MapSvgPick
@onready var map_edit_btn: Button = $Root/Column/Tabs/MapTab/MapLayerRow/MapEditBtn
@onready var map_cal_btn: Button = $Root/Column/Tabs/MapTab/MapLayerRow/MapCalBtn
@onready var map_svg_mgr_btn: Button = $Root/Column/Tabs/MapTab/MapLayerRow/MapSvgMgrBtn
@onready var rel_rows: VBoxContainer = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/RelSection/RelRows
@onready var rel_add_btn: Button = $Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/RelSection/RelAddBtn
@onready var ui_loc_btn: Button = $Root/Column/Tabs/LocTab/LocTop/UiLocBtn
@onready var loc_date_edit: LineEdit = $Root/Column/Tabs/LocTab/FmtSection/DateFmtRow/DateEdit
@onready var loc_time_edit: LineEdit = $Root/Column/Tabs/LocTab/FmtSection/TimeFmtRow/TimeEdit
@onready var loc_fmt_preview: Label = $Root/Column/Tabs/LocTab/FmtSection/FmtPreview
@onready var map_phen_layer_check: CheckBox = $Root/Column/Tabs/MapTab/MapLayerRow/MapPhenLayerCheck
@onready var map_fac_layer_check: CheckBox = $Root/Column/Tabs/MapTab/MapLayerRow/MapFacLayerCheck
@onready var map_tool_pick: OptionButton = $Root/Column/Tabs/MapTab/MapLayerRow/MapToolPick
@onready var map_obj_add_btn: Button = $Root/Column/Tabs/MapTab/MapLayerRow/MapObjAddBtn
@onready var map_obj_mod_btn: Button = $Root/Column/Tabs/MapTab/MapLayerRow/MapObjModBtn
@onready var map_obj_del_btn: Button = $Root/Column/Tabs/MapTab/MapLayerRow/MapObjDelBtn
@onready var map_float_btn: Button = $Root/Column/Tabs/MapTab/MapLayerRow/MapFloatBtn
@onready var map_city_edit_check: CheckBox = $Root/Column/Tabs/MapTab/MapLayerRow/MapCityEditCheck
@onready var map_phen_pick: OptionButton = $Root/Column/Tabs/MapTab/MapLayerRow/MapPhenPick
@onready var map_route_pick: OptionButton = $Root/Column/Tabs/MapTab/MapLayerRow/MapRoutePick
@onready var map_fac_pick: OptionButton = $Root/Column/Tabs/MapTab/MapLayerRow/MapFacPick
@onready var map_save_layer_btn: Button = $Root/Column/Tabs/MapTab/MapLayerRow/MapSaveLayerBtn
@onready var map_node_rows: VBoxContainer = $Root/Column/Tabs/MapTab/MapNodeRows
@onready var map_layer_hint: Label = $Root/Column/Tabs/MapTab/MapLayerHint

var phen_world_id := ""
var phen_data := {}      # Worlds/<id>.phenomena.json 内容
var fest_world_id := ""  # 节日页当前世界（Worlds/<id>.festivals.json，批C）
var fest_data := {}      # 节日列表文档 {"lists": {列表id: [条目…]}}
var fest_list_id := ""   # 节日页当前列表 id
var fac_world_id := ""   # 势力页当前世界（Worlds/<id>.factions.json，批D 前置）
var fac_data := {}       # 势力文档 {"factions": {势力id: {cities/calendar/calendar_alt/festivals}}}
var fac_faction_id := "" # 势力页当前势力 id
var cal_entry_idx := -1  # 历法页当前 calendars 下标（与世界页共用 current_world 文档）
var _cal_syncing := false
var cal_gen_mode := 0  # 0 固定 / 1 数列 / 2 闰月·公转式 / 3 闰月·周期 / 4 表达式
# 批N 批复「不想再遇到」：运行时不依赖新增全局类的缓存注册（用户检出 .godot 缓存陈旧时
# class_name 缺失会让整个脚本编译失败=页签变节点名/全下拉空）——一律用 preload 常量。
const AdsrEnvelope := preload("res://scripts/adsr_envelope.gd")
const FfvRoutes := preload("res://scripts/ffv_routes.gd")
var adsr_widget = null  # AdsrEnvelope 实例（preload 常量）
var gfac_data: Dictionary = {}   # Worlds/<w>.phenofactors.json 文档（批Q：随「世界页」加载）
var svg_doc: Dictionary = {}     # Worlds/<w>.svgassets.json（批Q：SVG 独立资产库）
var _map_layer_svg := false      # SVG 资产层编辑开
var _map_msvg := -1              # 选中资产下标
var _fest_syncing := false
var _fac_syncing := false
var res_world_id := ""   # 资源页当前世界（resources 附属文件，批D 批复）
var phen_index := -1


func _ready() -> void:
	SettingsStore.ensure_defaults()
	# 单实例锁（0.0.1 收官批复）：已有别的编辑器进程在跑 → 提示后退出
	if not SettingsStore.acquire_editor_lock():
		_lock_owned = false
		get_window().title = UiText.t("设置编辑器 · 幻想气象局")
		_lock_dialog = AcceptDialog.new()
		_lock_dialog.title = UiText.t("设置编辑器")
		_lock_dialog.dialog_text = UiText.t("设置编辑器已在运行（独立窗口）")
		_lock_dialog.ok_button_text = UiText.t("确定")
		_lock_dialog.confirmed.connect(func() -> void: get_tree().quit(0))
		add_child(_lock_dialog)
		_lock_dialog.popup_centered.call_deferred()
		var auto_quit := get_tree().create_timer(10.0)
		auto_quit.timeout.connect(func() -> void:
			if is_instance_valid(_lock_dialog):
				get_tree().quit(0))
		return
	_lock_owned = true
	# 界面语言跟随软件偏好：先登记场景里的静态文字（必须早于任何代码改写它们），再换成当前语言
	_prefs_ui_lang = str(SettingsStore.load_preferences().get("ui_lang", "zh"))
	UiText.set_language(_prefs_ui_lang)
	UiText.install(self, true)
	SettingsStore.apply_ui_font(_prefs_ui_lang)
	get_window().title = UiText.t("设置编辑器 · 幻想气象局")
	# 关窗口先走 close_requested 的脏检测（有未保存改动时会询问），不由场景树直接退出
	get_tree().auto_accept_quit = false
	_form_syncing = true

	var recovered := _load_recovery()
	# zh 表先就位：世界/城市下拉框的显示名要用它
	if _stash.has("loc:zh"):
		_zh_data = _stash["loc:zh"]
		_stash.erase("loc:zh")
	else:
		var zh := SettingsStore.load_localization()
		_zh_data = zh.data
		for e in zh.errors:
			_set_status(UiText.f("本地化文件警告：%s", [e]))
		_snapshot("loc:zh", _zh_data)
	_refresh_worlds()
	_refresh_cities()
	_select_world(world_ids[0] if not world_ids.is_empty() else "")
	_select_city(city_ids[0] if not city_ids.is_empty() else "")
	_refresh_loc_languages()  # m3.8 重写时漏掉：不填的话本地化页的语言下拉是空的，选不了要编辑的 yaml
	_select_loc_lang("zh" if SettingsStore.list_languages().has("zh") else SettingsStore.list_languages()[0])
	_fill_phen_picks()
	_select_phen_world(world_ids[0] if not world_ids.is_empty() else "")
	_select_fest_world(world_ids[0] if not world_ids.is_empty() else "")
	_select_fac_world(world_ids[0] if not world_ids.is_empty() else "")
	_select_res_world(world_ids[0] if not world_ids.is_empty() else "")
	_build_map_tab()
	_build_dialogs()
	_connect_signals()
	_set_tab_titles()
	_startup_audit()
	# 上次没保存的草稿：把对应的文档切到前台（数据已在暂存区）
	for key in recovered:
		match _kind(str(key)):
			"world":
				_select_world(_id(str(key)))
			"city":
				_select_city(_id(str(key)))
			"fest":
				_select_fest_world(_id(str(key)))
			"fac":
				_select_fac_world(_id(str(key)))
			"phen":
				_select_phen_world(_id(str(key)))
			"loc":
				if _id(str(key)) != "zh":
					_select_loc_lang(_id(str(key)))
	_pending_recovery = recovered
	_form_syncing = false
	_set_status(UiText.t("改动先进内存草稿（切换选择不丢，关闭时询问处理）；「保存当前页」立即落盘"))
	_apply_status()

	# 脏状态指示 + 草稿落盘（每半秒）
	_dirty_timer = Timer.new()
	_dirty_timer.wait_time = 0.5
	_dirty_timer.autostart = true
	_dirty_timer.timeout.connect(_on_dirty_tick)
	add_child(_dirty_timer)

	# 开发辅助：FF_EDITOR_TAB=0..6 启动时定位到指定页签
	var env_tab := OS.get_environment("FF_EDITOR_TAB")
	if env_tab.is_valid_int():
		tabs.current_tab = clampi(env_tab.to_int(), 0, tabs.get_tab_count() - 1)
	if not _pending_recovery.is_empty():
		_ask_recovery.call_deferred()


func _connect_signals() -> void:
	# —— 世界页 ——
	world_pick.item_selected.connect(_on_world_picked)
	climate_base_pick.item_selected.connect(_on_anchor_picked)
	core_pick.item_selected.connect(_on_core_picked)
	orbital_spin.value_changed.connect(_on_orbital_changed)
	rotation_spin.value_changed.connect(_on_orbital_changed)
	new_btn.pressed.connect(_on_world_created)
	time_add_btn.pressed.connect(_on_add_base_time)
	seed_edit.text_changed.connect(_on_seed_changed)
	# 世界参数 SpinBox → current_world 字段（保存时随世界 JSON 落盘）
	w_temp_sigma_spin.value_changed.connect(func(v: float) -> void: _on_world_param_changed("month_temp_sigma", v))
	w_smooth_spin.value_changed.connect(func(v: float) -> void: _on_world_param_changed("month_smoothing", v))
	# [m2.1 隐藏·下版本可能启用] axial_tilt_deg / day_hours
	w_total_spin.value_changed.connect(func(v: float) -> void: _on_world_param_changed("monthly_total_strength", v))
	w_spread_spin.value_changed.connect(func(v: float) -> void: _on_world_param_changed("phenomena_spread_days", v))
	w_comp_spin.value_changed.connect(func(v: float) -> void: _on_world_param_changed("annual_compensation", v))
	w_blend_spin.value_changed.connect(func(v: float) -> void: _on_world_param_changed("month_blend", v))
	stab_spin.value_changed.connect(func(v: float) -> void:
		if not _form_syncing and not current_city.is_empty():
			current_city["climate_stability"] = v)
	phen_smooth_spin.value_changed.connect(func(v: float) -> void:
		if not _form_syncing and not current_city.is_empty():
			current_city["phen_smoothing"] = v)

	# —— 城市页 ——
	city_pick.item_selected.connect(_on_city_picked)
	world_ref_pick.item_selected.connect(_on_city_world_ref)
	times_pick.item_selected.connect(_on_times_picked)
	calendar_pick.item_selected.connect(_on_calendar_picked)
	alt_pick.item_selected.connect(_on_alt_picked)
	alt_sub_pick.item_selected.connect(_on_alt_sub_picked)
	name_edit.text_changed.connect(_on_city_name_changed)
	long_spin.value_changed.connect(_on_geo_spin_changed)
	lati_spin.value_changed.connect(_on_geo_spin_changed)
	alti_spin.value_changed.connect(func(v: float) -> void:
		if not _form_syncing and not current_city.is_empty():
			current_city["alti"] = v)
	timez_spin.value_changed.connect(func(v: float) -> void:
		if not _form_syncing and not current_city.is_empty():
			current_city["timez"] = int(v))
	anchor_btn.toggled.connect(_on_anchor_toggled)
	wall_add_btn.pressed.connect(_on_add_wallpaper)
	effect_add_btn.pressed.connect(_on_add_effect)

	# —— 历法页（与世界页共用同一份世界文档；编辑即世界草稿的一部分）——
	cal_world_pick.item_selected.connect(_on_cal_world_picked)
	cal_entry_pick.item_selected.connect(_on_cal_entry_picked)
	cal_add_btn.pressed.connect(_on_cal_add)
	cal_del_btn.pressed.connect(_on_cal_del)
	cal_id_edit.text_changed.connect(_on_cal_id_changed)
	cal_kind_pick.item_selected.connect(_on_cal_kind_picked)
	cal_offset_spin.value_changed.connect(_on_cal_offset_changed)
	for s: SpinBox in [cal_ay_spin, cal_am_spin, cal_ad_spin, cal_gy_spin, cal_gm_spin, cal_gd_spin]:
		s.value_changed.connect(func(_v: float) -> void: _on_cal_anchor_changed())
	cal_month_add.pressed.connect(_on_cal_month_add)
	cal_insert_add.pressed.connect(_on_cal_insert_add)
	cal_base_check.toggled.connect(_on_cal_anchor_toggled)
	cal_core_check.toggled.connect(_on_cal_core_toggled)
	cal_gen_mode_pick.item_selected.connect(_on_cal_gen_mode_picked)
	cal_gen_apply_btn.pressed.connect(_on_cal_gen_apply)

	# —— 节日页 ——
	fest_world_pick.item_selected.connect(_on_fest_world_picked)
	fest_list_pick.item_selected.connect(_on_fest_list_picked)
	fest_add_btn.pressed.connect(_on_fest_add)
	fest_del_btn.pressed.connect(_on_fest_del)
	fest_list_id_edit.text_changed.connect(_on_fest_list_id_changed)
	fest_entry_add.pressed.connect(_on_fest_entry_add)

	# —— 势力页 ——
	fac_world_pick.item_selected.connect(_on_fac_world_picked)
	fac_pick.item_selected.connect(_on_fac_picked)
	fac_add_btn.pressed.connect(_on_fac_add)
	fac_del_btn.pressed.connect(_on_fac_del)
	fac_id_edit.text_changed.connect(_on_fac_id_changed)
	fac_cal_pick.item_selected.connect(_on_fac_cal_picked)
	fac_alt_pick.item_selected.connect(_on_fac_alt_picked)
	fac_apply_btn.pressed.connect(_on_fac_apply)

	# —— 资源页 ——
	res_world_pick.item_selected.connect(_on_res_world_picked)
	res_refresh_btn.pressed.connect(_rebuild_res_rows)

	# —— 现象页 ——
	phen_world_pick.item_selected.connect(_on_phen_world_picked)
	phen_pick.item_selected.connect(_on_phen_picked)
	phen_new_btn.pressed.connect(_on_phen_created)
	phen_trial_btn.pressed.connect(_on_trial_open)
	phen_del_btn.pressed.connect(_on_phen_deleted)
	phen_name_edit.text_changed.connect(_on_phen_name_changed)
	phen_shape_type_pick.item_selected.connect(_on_shape_type_picked)
	phen_where_pick.item_selected.connect(_on_where_picked)
	phen_scale_spin.value_changed.connect(func(v: float) -> void: _phen_set("scale_km", v))
	phen_speed_spin.value_changed.connect(func(v: float) -> void: _phen_set("speed_kmh", v))
	phen_axis_a_spin.value_changed.connect(func(v: float) -> void: _phen_set_axis(0, v))
	phen_axis_b_spin.value_changed.connect(func(v: float) -> void: _phen_set_axis(1, v))
	phen_th_spin.value_changed.connect(func(v: float) -> void: _phen_set_rule("temp_high", v))
	phen_tl_spin.value_changed.connect(func(v: float) -> void: _phen_set_rule("temp_low", v))
	phen_rb_spin.value_changed.connect(func(v: float) -> void: _phen_set_rule("rain_bias", v))
	phen_cd_spin.value_changed.connect(func(v: float) -> void: _phen_set_rule("cloud", v))
	phen_dur_min_spin.value_changed.connect(func(v: float) -> void: _phen_set_duration(0, v))
	phen_dur_max_spin.value_changed.connect(func(v: float) -> void: _phen_set_duration(1, v))
	phen_lat_min_spin.value_changed.connect(func(v: float) -> void: _phen_set_origin("lat_min", v))
	phen_lat_max_spin.value_changed.connect(func(v: float) -> void: _phen_set_origin("lat_max", v))
	phen_season_a_spin.value_changed.connect(func(v: float) -> void: _phen_set_origin_season(0, int(v)))
	phen_season_b_spin.value_changed.connect(func(v: float) -> void: _phen_set_origin_season(1, int(v)))
	phen_p_spin.value_changed.connect(func(v: float) -> void: _phen_set_origin("p_per_day", v))
	rel_add_btn.pressed.connect(_on_rel_add)
	phen_attack_spin.value_changed.connect(func(v: float) -> void: _phen_set_life("attack", v))
	phen_decay_spin.value_changed.connect(func(v: float) -> void: _phen_set_life("decay", v))
	phen_sus_lvl_spin.value_changed.connect(func(v: float) -> void: _phen_set_life("sustain", v))
	phen_release_spin.value_changed.connect(func(v: float) -> void: _phen_set_life("release", v))
	ui_loc_btn.pressed.connect(_on_ui_loc_open)
	loc_date_edit.text = str(SettingsStore.load_preferences().get("date_format", SettingsStore.DEFAULT_DATE_FORMAT))
	loc_time_edit.text = str(SettingsStore.load_preferences().get("time_format", SettingsStore.DEFAULT_TIME_FORMAT))
	loc_date_edit.text_changed.connect(_on_loc_fmt_changed)
	loc_time_edit.text_changed.connect(_on_loc_fmt_changed)
	_show_fmt_preview()
	map_phen_layer_check.toggled.connect(_on_map_phen_layer_toggled)
	map_fac_layer_check.toggled.connect(_on_map_fac_layer_toggled)
	map_phen_pick.item_selected.connect(_on_map_mphen_picked)
	map_route_pick.item_selected.connect(_on_map_mroute_picked)
	map_fac_pick.item_selected.connect(_on_map_mfac_picked)
	map_save_layer_btn.pressed.connect(_on_map_save_layers)
	map_svg_layer_check.toggled.connect(_on_map_svg_layer_toggled)
	map_svg_pick.item_selected.connect(_on_map_svg_picked)
	map_edit_btn.pressed.connect(_on_map_edit_win)
	map_cal_btn.pressed.connect(_on_map_cal_win)
	map_svg_mgr_btn.pressed.connect(_on_svg_mgr_open)
	map_obj_add_btn.pressed.connect(_on_map_obj_add)
	map_obj_mod_btn.pressed.connect(_on_map_obj_mod)
	map_obj_del_btn.pressed.connect(_on_map_obj_del)
	map_float_btn.pressed.connect(_on_map_float_btn)
	map_city_edit_check.toggled.connect(func(on: bool) -> void:
		_map_city_edit = on
		_set_status(UiText.t("城市定位已开启：点击选中、按住拖动城市") if on
				else UiText.t("城市定位已关闭：点击地图不再碰城市标点")))
	map_tool_pick.clear()
	map_tool_pick.add_item(UiText.t("工具：选择（拖动编辑）"), 0)
	map_tool_pick.add_item(UiText.t("钢笔（单击角点 · 拖动=平滑锚）"), 0)
	map_tool_pick.item_selected.connect(func(idx: int) -> void:
		_map_tool = "select" if idx == 0 else "pen"
		_geo_sel = -1
		map_view.queue_redraw())
	# 批Z 实锤：点完「新建」按钮焦点留在按钮上——再按 Enter 会**再次触发新建**
	# （默认位置的点就是这么冒出来的）。地图页所有按钮一律不吃键盘焦点。
	for btn in $Root/Column/Tabs/MapTab.find_children("", "Button", true, false):
		(btn as Button).focus_mode = Control.FOCUS_NONE
	_build_map_subwindows()
	phen_shape_rand_spin.value_changed.connect(func(v: float) -> void: _phen_set("shape_rand_km", v))
	phen_shape_asset_pick.item_selected.connect(func(idx: int) -> void:
		_phen_set_shape("asset", str(phen_shape_asset_pick.get_item_metadata(idx)))
		_phen_set_shape("type", "svg"))
	ffv_import_btn.pressed.connect(_on_ffv_import_pick)
	ffv_export_btn.pressed.connect(_on_ffv_export_pick)
	clim_city_pick.item_selected.connect(_on_clim_city_picked)
	clim_add_btn.pressed.connect(_on_clim_add_row)
	clim_save_btn.pressed.connect(_on_clim_save)
	gf_add_btn.pressed.connect(_on_gf_add)
	gf_save_btn.pressed.connect(_on_gf_save)

	# —— 本地化页 ——
	loc_add_btn.pressed.connect(_on_loc_add)
	loc_lang_pick.item_selected.connect(_on_loc_lang_picked)
	loc_new_lang_btn.pressed.connect(_on_lang_created)
	loc_use_btn.pressed.connect(_on_use_lang)
	loc_import_btn.pressed.connect(_on_loc_import)
	loc_name_edit.text_changed.connect(_on_loc_name_changed)
	loc_font_edit.text_changed.connect(_on_loc_font_changed)
	loc_font_btn.pressed.connect(_on_loc_font_browse)

	# —— 地图页 ——
	map_world_pick.item_selected.connect(_on_map_world_picked)
	map_city_pick.item_selected.connect(_on_map_city_picked)
	map_load_btn.pressed.connect(_on_map_load)
	map_proj_pick.item_selected.connect(_on_map_proj_picked)
	map_lat_top_spin.value_changed.connect(_on_map_lat_top_changed)
	map_lat_bottom_spin.value_changed.connect(_on_map_lat_bottom_changed)
	map_center_spin.value_changed.connect(_on_map_center_changed)
	map_span_spin.value_changed.connect(_on_map_span_changed)
	map_aspect_btn.pressed.connect(_on_map_aspect_pressed)
	map_pick_zero_btn.toggled.connect(_on_map_pick_zero_toggled)
	map_equator_btn.toggled.connect(_on_map_pick_equator_toggled)
	map_reset_btn.pressed.connect(_reset_map_view)
	map_view.draw.connect(_draw_map_view)
	map_view.gui_input.connect(_on_map_gui_input)
	map_view.mouse_exited.connect(func() -> void:
		_map_hover_in = false
		_map_mouse_px = Vector2(-1, -1)  # 画布外：收掉钢笔预览/闭合圈
		map_view.queue_redraw()
		_update_map_readout())

	# —— 重命名（引用同步）——
	world_rename_btn.pressed.connect(func() -> void: _open_rename("world", current_world_id))
	city_rename_btn.pressed.connect(func() -> void: _open_rename("city", current_city_id))
	cal_rename_btn.pressed.connect(func() -> void:
		var e := _cal_entry()
		_open_rename("calendar", str(e.get("id", ""))))
	fest_rename_btn.pressed.connect(func() -> void: _open_rename("felist", fest_list_id))
	fac_rename_btn.pressed.connect(func() -> void: _open_rename("faction", fac_faction_id))

	# —— 底部按钮与退出 ——
	save_btn.pressed.connect(_on_save)
	save_all_btn.pressed.connect(_on_save_all)
	revert_btn.pressed.connect(_on_revert)
	get_window().close_requested.connect(_on_close_request)


func _set_tab_titles() -> void:
	tabs.set_tab_title(0, UiText.t("世界"))
	tabs.set_tab_title(1, UiText.t("城市"))
	tabs.set_tab_title(2, UiText.t("历法"))
	tabs.set_tab_title(3, UiText.t("节日"))
	tabs.set_tab_title(4, UiText.t("势力"))
	tabs.set_tab_title(5, UiText.t("资源"))
	tabs.set_tab_title(6, UiText.t("现象"))
	tabs.set_tab_title(7, UiText.t("地图"))
	tabs.set_tab_title(8, UiText.t("本地化"))
	tabs.set_tab_title(9, UiText.t("气候"))


## 启动自检（批N 批复「这种问题我不想再遇到」）：页签显示原始节点名 / 关键下拉空 =
## 启动序列在中途出过错——把诊断写进日志与状态栏，而不是无声烂掉。
func _startup_audit() -> void:
	var unnamed := PackedStringArray()
	for i in tabs.get_tab_count():
		var child := tabs.get_child(i)
		if tabs.get_tab_title(i) == str(child.name):
			unnamed.append(str(child.name))
	if not unnamed.is_empty():
		push_error("编辑器启动未完成：页签未命名 %s —— _ready 在 _set_tab_titles 之前出错"
				% [", ".join(unnamed)])
		_set_status(UiText.t("⚠ 启动未完成（页签显示原始名、部分下拉为空）——查日志里此行上方的 SCRIPT ERROR 定位出错的数据文件"))
	for pair in [[world_pick, "world_pick"], [city_pick, "city_pick"], [map_world_pick, "map_world_pick"],
			[phen_world_pick, "phen_world_pick"], [loc_lang_pick, "loc_lang_pick"]]:
		var pk: OptionButton = pair[0]
		if not pk.disabled and pk.item_count == 0:
			push_error("启动自检：%s 为空（应有可选项）" % str(pair[1]))


func _build_dialogs() -> void:
	# 退出时脏检测：未保存改动 → 保存全部 / 放弃 / 取消
	_close_dialog = ConfirmationDialog.new()
	_close_dialog.confirmed.connect(_save_all_then_quit)
	_close_discard_btn = _close_dialog.add_button("", false, "discard")
	_close_dialog.custom_action.connect(func(action: String) -> void:
		if action == "discard":
			_discard_all_then_quit())
	add_child(_close_dialog)
	# 上次未保存的草稿：恢复 / 放弃
	_recover_dialog = ConfirmationDialog.new()
	_recover_dialog.exclusive = true
	_recover_dialog.confirmed.connect(_keep_recovery)
	_recover_discard_btn = _recover_dialog.add_button("", true, "discard")
	_recover_dialog.custom_action.connect(func(action: String) -> void:
		if action == "discard":
			_discard_recovery())
	add_child(_recover_dialog)
	# 重命名（引用同步，m4.8 修复：此前对话框从未被构建——_popup 对 null 报错，用户看到「没做/故障」）
	_rename_dialog = ConfirmationDialog.new()
	_rename_dialog.title = UiText.t("重命名（引用同步）")
	_rename_dialog.dialog_text = UiText.t("新 id：所有引用此 id 的实体将同步修改（城市/势力/节日/本地化名）。")
	_rename_dialog.min_size = Vector2i(440, 0)
	var rename_host: Container = null
	if _rename_dialog.has_method("get_vbox"):
		rename_host = _rename_dialog.call("get_vbox")
	if rename_host == null:
		rename_host = VBoxContainer.new()
		rename_host.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_rename_dialog.add_child(rename_host)
	_rename_edit = LineEdit.new()
	_rename_edit.custom_minimum_size = Vector2(360, 0)
	rename_host.add_child(_rename_edit)
	_rename_dialog.get_ok_button().text = UiText.t("重命名")
	_rename_dialog.get_cancel_button().text = UiText.t("取消")
	_rename_dialog.confirmed.connect(_on_rename_confirmed)
	add_child(_rename_dialog)
	_apply_dialog_texts()


func _apply_dialog_texts() -> void:
	_close_dialog.title = UiText.t("未保存的改动")
	_close_dialog.ok_button_text = UiText.t("保存全部并退出")
	_close_discard_btn.text = UiText.t("不保存退出")
	_close_dialog.get_cancel_button().text = UiText.t("取消")
	_recover_dialog.title = UiText.t("恢复未保存的草稿")
	_recover_dialog.ok_button_text = UiText.t("保留草稿")
	_recover_discard_btn.text = UiText.t("放弃草稿")
	_recover_dialog.get_cancel_button().visible = false
	_rename_dialog.title = UiText.t("重命名（引用同步）")
	_rename_dialog.dialog_text = UiText.t("新 id：所有引用此 id 的实体将同步修改（城市/势力/节日/本地化名）。")
	_rename_dialog.ok_button_text = UiText.t("重命名")
	_rename_dialog.get_cancel_button().text = UiText.t("取消")


# ———————— 文档模型：key = "种类:ID" ————————
## 种类：world / city / phen / loc。打开着的文档各一份数据引用；不在前台但有未保存改动的在暂存区。

func _kind(key: String) -> String:
	return key.get_slice(":", 0)


func _id(key: String) -> String:
	return key.get_slice(":", 1)


func _open_keys() -> Array:
	var keys := []
	if current_world_id != "":
		keys.append("world:" + current_world_id)
	if current_city_id != "":
		keys.append("city:" + current_city_id)
	if fest_world_id != "":
		keys.append("fest:" + fest_world_id)
	if fac_world_id != "":
		keys.append("fac:" + fac_world_id)
	if phen_world_id != "":
		keys.append("phen:" + phen_world_id)
	if _loc_lang != "":
		keys.append("loc:" + _loc_lang)
	if not _zh_data.is_empty():
		keys.append("loc:zh")
	return keys


## 文档数据（可写引用）。不在前台的取暂存区；都没有返回空字典。
func _doc_data(key: String) -> Dictionary:
	if key == "world:" + current_world_id:
		return current_world
	if key == "city:" + current_city_id:
		return current_city
	if key == "fest:" + fest_world_id:
		return fest_data
	if key == "fac:" + fac_world_id:
		return fac_data
	if key == "phen:" + phen_world_id:
		return phen_data
	if key == "loc:" + _loc_lang:
		return _loc_lang_data
	if key == "loc:zh":
		return _zh_data
	var s = _stash.get(key, {})
	return s if typeof(s) == TYPE_DICTIONARY else {}


## 从磁盘读一份文档（与打开文档时同口径：世界的 map 字段补全骨架）。
func _load_doc(key: String) -> Dictionary:
	var id := _id(key)
	if id.is_empty():
		return {}
	match _kind(key):
		"world":
			var w := SettingsStore.load_world(id)
			var m = w.get("map")
			w["map"] = MapProjection.normalized(m if typeof(m) == TYPE_DICTIONARY else {})
			return w
		"city":
			return SettingsStore.load_city(id)
		"fest":
			return SettingsStore.load_world_festivals(id)
		"fac":
			return SettingsStore.load_world_factions(id)
		"phen":
			return SettingsStore.load_phenomena(id)
		"loc":
			return SettingsStore.load_localization_file(SettingsStore.loc_path(id)).data
	return {}


func _doc_write(key: String, data: Dictionary) -> Error:
	var id := _id(key)
	match _kind(key):
		"world":
			return SettingsStore.save_world(id, data)
		"city":
			return SettingsStore.save_city(id, data)
		"fest":
			return SettingsStore.save_world_festivals(id, data)
		"fac":
			return SettingsStore.save_world_factions(id, data)
		"phen":
			return SettingsStore.save_phenomena(id, data)
		"loc":
			return SettingsStore.save_localization_file(SettingsStore.loc_path(id), data)
	return ERR_INVALID_PARAMETER


func _doc_exists(key: String) -> bool:
	var id := _id(key)
	if id.is_empty():
		return false
	match _kind(key):
		"world", "phen", "fest", "fac":
			return SettingsStore.list_world_ids().has(id)
		"city":
			return SettingsStore.list_city_ids().has(id)
		"loc":
			return true
	return false


func _doc_label(key: String) -> String:
	var id := _id(key)
	match _kind(key):
		"world":
			return UiText.f("世界 %s", [id])
		"city":
			var name := _zh_name("cities", id)
			return UiText.f("城市 %s", [UiText.f(FMT_ID_NAME, [id, name]) if not name.is_empty() else id])
		"fest":
			return UiText.f("节日列表 %s", [id])
		"fac":
			return UiText.f("势力 %s", [id])
		"phen":
			return UiText.f("现象模板 %s", [id])
	return UiText.f("本地化 %s", [SettingsStore.language_display_name(id)])


func _snapshot(key: String, data: Dictionary) -> void:
	_snapshots[key] = data.duplicate(true)


func _is_changed(key: String, data: Dictionary) -> bool:
	if data.is_empty() or not _snapshots.has(key):
		return false
	return hash(JSON.stringify(data)) != hash(JSON.stringify(_snapshots[key]))


## 离开一份文档：有未保存改动就进暂存区。
func _stash_open(key: String, data: Dictionary) -> void:
	if _suspend_stash or key.ends_with(":") or not _is_changed(key, data):
		return
	_stash[key] = data


## 全部未保存的文档 key（前台的 + 暂存区的）。
func _dirty_keys() -> Array:
	var out := []
	var keys := _open_keys()
	for k in _stash:
		if not keys.has(k):
			keys.append(k)
	for key in keys:
		if _is_changed(str(key), _doc_data(str(key))):
			out.append(key)
	return out


## 当前页正在编辑的文档；没有返回空串。
func _tab_doc_key(tab: int) -> String:
	match tab:
		0, 2, 7:
			return "world:" + current_world_id
		1:
			return "city:" + current_city_id
		3:
			return "fest:" + fest_world_id
		4:
			return "fac:" + fac_world_id
		6:
			return "phen:" + phen_world_id
	return "loc:" + _loc_lang


# ———————— 草稿落盘与恢复 ————————

## 草稿目录：默认 user://editor_drafts；开发辅助 FF_DRAFT_DIR 可重定向（测试不污染真实草稿）。
static func draft_dir() -> String:
	var env := OS.get_environment("FF_DRAFT_DIR")
	return env if not env.is_empty() else "user://editor_drafts"


func _draft_file(key: String) -> String:
	# 文件名取 key 的指纹；真正的 key 存在文件内容里（_draft_file_keys 读它）
	return draft_dir().path_join(key.md5_text() + ".json")


## 草稿架构戳：文档结构变更的批次必须递增——启动恢复时戳不匹配的草稿直接弃用，
## 旧架构草稿绝不会被新代码处理（m4.19 前的 base_dates/旧 life 草稿曾让启动链崩掉）。
const DRAFT_SCHEMA := 20261203


func _write_draft(key: String, data: Dictionary) -> void:
	var text := JSON.stringify(data)
	var h := hash(text)
	if _draft_hash.has(key) and _draft_hash[key] == h and FileAccess.file_exists(_draft_file(key)):
		return
	DirAccess.make_dir_recursive_absolute(draft_dir())
	var f := FileAccess.open(_draft_file(key), FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify({"key": key, "schema": DRAFT_SCHEMA,
			"time": Time.get_unix_time_from_system(), "data": data}, "\t") + "\n")
	_draft_hash[key] = h


func _remove_draft(key: String) -> void:
	_draft_hash.erase(key)
	var p := _draft_file(key)
	if FileAccess.file_exists(p):
		DirAccess.remove_absolute(p)


## 草稿目录里现存的所有文档 key（key 记在文件内容里，文件名是指纹）。
func _draft_file_keys() -> Array:
	var out := []
	var dir := DirAccess.open(draft_dir())
	if dir == null:
		return out
	for f in dir.get_files():
		if not f.ends_with(".json"):
			continue
		var file := FileAccess.open(draft_dir().path_join(f), FileAccess.READ)
		var parsed = JSON.parse_string(file.get_as_text()) if file != null else null
		if typeof(parsed) == TYPE_DICTIONARY and typeof(parsed.get("key", null)) == TYPE_STRING:
			out.append(str(parsed["key"]))
	return out


## 让磁盘上的草稿与内存里的未保存改动保持一致：有改动的写，已不再有改动的删。
func _sync_drafts() -> void:
	var dirty := _dirty_keys()
	for key in dirty:
		_write_draft(str(key), _doc_data(str(key)))
	for key in _draft_file_keys():
		if not dirty.has(key):
			_remove_draft(str(key))


## 启动时把上次的草稿装进暂存区，返回需要用户确认的草稿 key。
func _load_recovery() -> Array:
	var out := []
	for key in _draft_file_keys():
		var f := FileAccess.open(_draft_file(str(key)), FileAccess.READ)
		var parsed = JSON.parse_string(f.get_as_text()) if f != null else null
		var data = parsed.get("data") if typeof(parsed) == TYPE_DICTIONARY else null
		if typeof(parsed) == TYPE_DICTIONARY and int(parsed.get("schema", 0)) != DRAFT_SCHEMA:
			_remove_draft(str(key))  # 旧架构草稿：直接弃用（架构迁移后的残留绝不能进新代码）
			continue
		if typeof(data) != TYPE_DICTIONARY or not _doc_exists(str(key)):
			_remove_draft(str(key))  # 残缺的草稿，或文档已不存在（城市 CSV / 世界文件被删）
			continue
		var disk := _load_doc(str(key))
		if hash(JSON.stringify(data)) == hash(JSON.stringify(disk)):
			_remove_draft(str(key))  # 与磁盘一致：当初保存过，只是没来得及清草稿
			continue
		_stash[key] = data
		_snapshots[key] = disk
		out.append(key)
	return out


func _ask_recovery() -> void:
	if _pending_recovery.is_empty():
		return
	var lines := PackedStringArray()
	for key in _pending_recovery:
		lines.append("· " + _doc_label(str(key)))
	_recover_dialog.dialog_text = UiText.f("上次编辑器没有正常保存就关闭了，留下 %d 份未保存的草稿：",
			[_pending_recovery.size()]) + "\n" + "\n".join(lines) + "\n" \
			+ UiText.t("它们已按原样载入（仍标记为未保存）。要保留吗？")
	_recover_dialog.popup_centered()


func _keep_recovery() -> void:
	var n := _pending_recovery.size()
	_pending_recovery = []
	_set_status(UiText.f("已恢复 %d 份草稿（仍是未保存状态，可继续编辑或用「放弃本页改动」丢弃）", [n]))


func _discard_recovery() -> void:
	_suspend_stash = true
	for key in _pending_recovery:
		_stash.erase(key)
		_remove_draft(str(key))
	_pending_recovery = []
	_refresh_worlds()
	_select_world(current_world_id)
	_select_city(current_city_id)
	_refresh_phen_worlds()
	_select_phen_world(phen_world_id)
	_zh_data = _load_doc("loc:zh")
	_snapshot("loc:zh", _zh_data)
	_refresh_loc_languages()
	_select_loc_lang(_loc_lang)
	_suspend_stash = false
	_set_status(UiText.t("已放弃上次的草稿"))


func _on_dirty_tick() -> void:
	_apply_status()
	_sync_drafts()


# ———————— 世界页 ————————

func _refresh_worlds() -> void:
	world_ids = SettingsStore.list_world_ids()
	world_pick.clear()
	for id in world_ids:
		var disp := _zh_name("worlds", id)
		world_pick.add_item(UiText.f(FMT_ID_NAME, [id, disp]) if not disp.is_empty() else id, 0)
		world_pick.set_item_metadata(world_pick.item_count - 1, id)
	if world_ids.is_empty():
		world_pick.add_item(UiText.t("（Worlds/ 下没有世界文件）"), 0)
		world_pick.set_item_disabled(0, true)
	_refresh_map_worlds()
	_refresh_phen_worlds()
	_refresh_cal_picks()
	_refresh_fest_worlds()
	_refresh_fac_worlds()
	_refresh_res_worlds()
	_refresh_clim_citys()


func _select_world(id: String) -> void:
	_stash_open("world:" + current_world_id, current_world)
	current_world_id = id
	var key := "world:" + id
	if id == "":
		current_world = {}
	elif _stash.has(key):
		current_world = _stash[key]
		_stash.erase(key)
	else:
		current_world = _load_doc(key)
		_snapshot(key, current_world)
	var was := _form_syncing
	_form_syncing = true
	for i in world_pick.item_count:
		if str(world_pick.get_item_metadata(i)) == id:
			world_pick.select(i)
			break
	seed_edit.text = str(current_world.get("seed", ""))
	seed_edit.editable = id != ""
	_refresh_role_picks()
	_sync_orbit_fields()
	for sp in [w_temp_sigma_spin, w_smooth_spin, w_total_spin, w_spread_spin, w_comp_spin, w_blend_spin]:
		sp.editable = id != ""
	# [m2.1 隐藏·下版本可能启用] axial_tilt_deg / day_hours 的回填行
	w_temp_sigma_spin.value = float(current_world.get("month_temp_sigma", 2.2))
	w_smooth_spin.value = float(current_world.get("month_smoothing", 0.5))
	w_total_spin.value = float(current_world.get("monthly_total_strength", 0.0))
	w_spread_spin.value = float(current_world.get("phenomena_spread_days", 7.0))
	w_comp_spin.value = float(current_world.get("annual_compensation", 0.0))
	w_blend_spin.set_value_no_signal(float(current_world.get("month_blend", 1.0)))
	_rebuild_time_rows()
	_form_syncing = was
	_sync_map_controls()
	# 历法页与世界页共用同一份文档：世界切换（含 _ready 首次选择）必须重建历法页——
	# 否则条目下拉停在「世界未加载」时的空态（用户实测：历法页下拉为空）
	cal_entry_idx = -1
	_rebuild_cal_entry_pick()
	_rebuild_cal_form()
	_refresh_cal_gen()
	# 因子/SVG 资产随世界页加载（批Q：因子=世界所属，在世界添加）
	gfac_data = _load_doc("pfac:" + id)
	_normalize_gfac_doc(gfac_data)
	svg_doc = SettingsStore.load_svg_assets(id)
	_rebuild_gf_rows()
	_refresh_map_layers()


func _on_world_picked(index: int) -> void:
	_select_world(str(world_pick.get_item_metadata(index)))


func _on_seed_changed(text: String) -> void:
	if not _form_syncing and not current_world.is_empty():
		current_world["seed"] = text.strip_edges()


func _on_world_param_changed(key: String, v: float) -> void:
	if not _form_syncing and not current_world.is_empty():
		current_world[key] = v


func _on_world_created() -> void:
	var id := new_id_edit.text.strip_edges()
	if id.is_empty():
		_set_status(UiText.t("请先在右侧输入新世界 ID"))
		return
	if id.contains("/") or id.contains("\\") or id.contains(":") or id.contains("."):
		_set_status(UiText.t("ID 不能包含斜杠、冒号或句点"))
		return
	if world_ids.has(id):
		_set_status(UiText.f("世界 %s 已存在", [id]))
		return
	var fresh: Dictionary = SettingsStore.WORLD_DEFAULTS.duplicate(true)
	fresh["map"] = MapProjection.normalized({})  # 新世界文件直接带完整的地图骨架
	SettingsStore.save_world(id, fresh)
	_ensure_loc_group("worlds")[id] = id
	SettingsStore.seed_standard_name("worlds", id)  # 新世界的地名键补进所有标准语言（留空按回退链替补）
	_refresh_worlds()
	_select_world(id)
	new_id_edit.text = ""
	_set_status(UiText.f("已创建 Worlds/%s.json（尚未保存本地化改名）", [id]))


## 世界页历法角色配置（批J 批复）：世界锚定历（单选）+ 世界气候中核历（单选）。
## 候选 = 「历法」页勾选了对应角色的条目；空 = 默认（裁剪公历 / 12 月均分）。
func _refresh_role_picks() -> void:
	if current_world.is_empty():
		return
	var wa := str(current_world.get("anchor_calendar", ""))
	var wc := str(current_world.get("world_core", ""))
	climate_base_pick.clear()
	climate_base_pick.add_item(UiText.t("（无——裁剪公历默认）"), 0)
	climate_base_pick.set_item_metadata(0, "")
	core_pick.clear()
	core_pick.add_item(UiText.t("（无——12 月均分默认）"), 0)
	core_pick.set_item_metadata(0, "")
	var ia := 0
	var ic := 0
	for e in SettingsStore.calendar_entries(current_world):
		var eid := str(e.get("id", ""))
		if bool(e.get("anchor", false)):
			ia += 1
			climate_base_pick.add_item(eid, 0)
			climate_base_pick.set_item_metadata(ia, eid)
			if eid == wa:
				climate_base_pick.select(ia)
		if bool(e.get("core", false)):
			ic += 1
			core_pick.add_item(eid, 0)
			core_pick.set_item_metadata(ic, eid)
			if eid == wc:
				core_pick.select(ic)
	if wa.is_empty():
		climate_base_pick.select(0)
	if wc.is_empty():
		core_pick.select(0)


func _on_anchor_picked(index: int) -> void:
	if _form_syncing or current_world.is_empty():
		return
	current_world["anchor_calendar"] = str(climate_base_pick.get_item_metadata(index))
	_rebuild_cal_form()  # 世界锚定历换选 → 历法页锁定状态即时刷新


func _on_core_picked(index: int) -> void:
	if _form_syncing or current_world.is_empty():
		return
	current_world["world_core"] = str(core_pick.get_item_metadata(index))


func _sync_orbit_fields() -> void:
	orbital_spin.set_value_no_signal(float(current_world.get("orbital_days", 365.2422)))
	rotation_spin.set_value_no_signal(float(current_world.get("rotation_days", 0.99727)))
	_update_solar_label()


func _on_orbital_changed(_v: float) -> void:
	if _form_syncing or current_world.is_empty():
		return
	current_world["orbital_days"] = float(orbital_spin.value)
	current_world["rotation_days"] = float(rotation_spin.value)
	_update_solar_label()


func _update_solar_label() -> void:
	if current_world.is_empty():
		solar_label.text = ""
		return
	if float(current_world.get("orbital_days", 0)) <= 0.0 \
			or float(current_world.get("rotation_days", 0.0)) == 0.0:
		solar_label.text = UiText.t("⚠ 公转/自转参数非法")
		return
	if SettingsStore.is_tidal_lock(current_world):
		solar_label.text = UiText.t("⚠ 潮汐锁定/半锁定（自转/公转 ∈ 0.8~1.25，0.0.3 再议特殊历法）")
		return
	solar_label.text = UiText.f("太阳日 %.3f 地球日 · 公转年 %.2f 太阳日",
			[SettingsStore.solar_day_days(current_world), SettingsStore.orbital_year_solar(current_world)])


func _rebuild_time_rows() -> void:
	_clear_children(time_rows)
	if current_world.is_empty():
		return
	var arr: Array = current_world.get("base_times", [])
	for entry in arr:
		var e: Dictionary = entry
		time_rows.add_child(_make_base_row(e, "offset_minutes", UiText.t("偏差分钟"), -1440, 1440,
				func() -> void:
					current_world["base_times"].erase(e)
					_rebuild_time_rows()))


func _make_base_row(entry: Dictionary, num_key: String, num_label: String,
		lo: int, hi: int, on_remove: Callable) -> HBoxContainer:
	var box := HBoxContainer.new()
	var id_edit := LineEdit.new()
	id_edit.text = str(entry.get("id", ""))
	id_edit.placeholder_text = "id"
	id_edit.custom_minimum_size = Vector2(160, 0)
	id_edit.text_changed.connect(func(t: String) -> void: entry["id"] = t)
	var num := SpinBox.new()
	num.min_value = lo
	num.max_value = hi
	num.step = 1
	num.value = float(int(entry.get(num_key, 0)))
	num.custom_minimum_size = Vector2(150, 0)
	num.value_changed.connect(func(v: float) -> void: entry[num_key] = int(v))
	var lab := Label.new()
	lab.text = num_label
	lab.modulate = Color(0.75, 0.8, 0.88)
	var del := Button.new()
	del.text = "✕"
	del.pressed.connect(on_remove)
	box.add_child(id_edit)
	box.add_child(lab)
	box.add_child(num)
	box.add_child(del)
	return box


func _on_add_base_time() -> void:
	if current_world.is_empty():
		return
	current_world["base_times"].append({"id": "", "offset_minutes": 0})
	_rebuild_time_rows()


# ———————— 城市页 ————————

func _refresh_cities() -> void:
	city_ids = SettingsStore.list_city_ids()
	city_pick.clear()
	for id in city_ids:
		var disp := _zh_name("cities", id)
		city_pick.add_item(UiText.f(FMT_ID_NAME, [id, disp]) if not disp.is_empty() else id, 0)
		city_pick.set_item_metadata(city_pick.item_count - 1, id)
	if city_ids.is_empty():
		city_pick.add_item(UiText.t("（Climate/ 下没有城市 CSV）"), 0)
		city_pick.set_item_disabled(0, true)
	_refresh_map_cities()


func _select_city(id: String) -> void:
	_stash_open("city:" + current_city_id, current_city)
	current_city_id = id
	var key := "city:" + id
	if id == "":
		current_city = {}
	elif _stash.has(key):
		current_city = _stash[key]
		_stash.erase(key)
	else:
		current_city = _load_doc(key)
		_snapshot(key, current_city)
	var was := _form_syncing
	_form_syncing = true
	for i in city_pick.item_count:
		if str(city_pick.get_item_metadata(i)) == id:
			city_pick.select(i)
			break
	var enabled := id != ""
	_set_city_form_enabled(enabled)
	# 名称取内存里的 zh 表：刚改过名还没保存时，切回来不能又显示磁盘上的旧名
	name_edit.text = _zh_name("cities", id)
	alti_spin.value = float(current_city.get("alti", 0.0))
	timez_spin.value = float(int(current_city.get("timez", 0)))
	_refresh_world_ref_pick()
	_rebuild_system_picks()
	_sync_alt_sub()
	stab_spin.set_value_no_signal(float(current_city.get("climate_stability", 1.0)))
	phen_smooth_spin.set_value_no_signal(float(current_city.get("phen_smoothing", 0.0)))
	_rebuild_dict_rows(wall_rows, "wallpaper", UiText.t("壁纸路径，逗号分隔"))
	_rebuild_dict_rows(effect_rows, "effects", UiText.t("效果标识，逗号分隔"))
	_update_geo_inputs()
	_form_syncing = was
	map_view.queue_redraw()


func _form_controls() -> Array:
	return [world_ref_pick, name_edit, long_spin, lati_spin, alti_spin, timez_spin,
			times_pick, calendar_pick, alt_pick, alt_sub_pick, wall_add_btn, effect_add_btn]


func _set_city_form_enabled(enabled: bool) -> void:
	for c in _form_controls():
		if c is LineEdit or c is SpinBox:
			c.editable = enabled
		else:
			c.disabled = not enabled


## 经纬度输入框与「经纬度锁定」按钮的回填。
## 锁定（anchor = latlong）：输入框可编辑，城市在图上的位置由经纬度决定；
## 未锁定（anchor = map）：输入框只读，显示由图上位置换算出的经纬度。
func _update_geo_inputs() -> void:
	var has := not current_city.is_empty()
	var locked := has and str(current_city.get("anchor", ANCHOR_LATLONG)) == ANCHOR_LATLONG
	anchor_btn.set_pressed_no_signal(locked)
	anchor_btn.disabled = not has
	long_spin.editable = has and locked
	lati_spin.editable = has and locked
	if has and not locked:
		var ll := MapProjection.from_uv(_map_xy(current_city), _map_cfg_for_world(str(current_city.get("world", ""))))
		var was := _form_syncing
		_form_syncing = true
		long_spin.value = _round2(ll.y)
		lati_spin.value = _round2(ll.x)
		_form_syncing = was


## 城市在参考图上的位置（归一化坐标）。
func _map_xy(cd: Dictionary) -> Vector2:
	return Vector2(float(cd.get("map_x", 0.0)), float(cd.get("map_y", 0.0)))


func _on_city_picked(index: int) -> void:
	_select_city(str(city_pick.get_item_metadata(index)))


func _refresh_world_ref_pick() -> void:
	world_ref_pick.clear()
	world_ref_pick.add_item(UiText.t("（未指定）"), 0)
	world_ref_pick.set_item_metadata(0, "")
	for i in world_ids.size():
		var id: String = world_ids[i]
		var disp := _zh_name("worlds", id)
		world_ref_pick.add_item(UiText.f(FMT_ID_NAME, [id, disp]) if not disp.is_empty() else id, 0)
		world_ref_pick.set_item_metadata(i + 1, id)
	var want: String = str(current_city.get("world", ""))
	for i in world_ref_pick.item_count:
		if str(world_ref_pick.get_item_metadata(i)) == want:
			world_ref_pick.select(i)
			break


func _on_city_world_ref(index: int) -> void:
	if current_city.is_empty():
		return
	current_city["world"] = str(world_ref_pick.get_item_metadata(index))
	# 世界换了：可用的历法/节日列表都变了——失效的分配会被保存口径与运行期过滤掉
	_rebuild_system_picks()
	_update_geo_inputs()
	_refresh_map_cities()  # 地图页按“所属世界”列城市


func _rebuild_system_picks() -> void:
	var w := {}
	var wid: String = str(current_city.get("world", ""))
	if wid != "" and world_ids.has(wid):
		w = SettingsStore.load_world(wid)
	_fill_system_pick(times_pick, w.get("base_times", []), UiText.t("（未指定 → UTC）"),
			str(current_city.get("times", "")), UiText.t("分钟"))
	_fill_system_pick(calendar_pick, SettingsStore.calendar_entries(w), UiText.t("（未指定 → 公历）"),
			str(current_city.get("calendar", "")), UiText.t("天"))
	_fill_system_pick(alt_pick, SettingsStore.calendar_entries(w), UiText.t("（不使用）"),
			str(current_city.get("calendar_alt", "")), UiText.t("天"))
	_rebuild_fest_boxes()


## 城市页节日列表勾选（批C：多选分配；列表来自所属世界的 festivals 文件）。
func _rebuild_fest_boxes() -> void:
	_clear_children(fest_boxes)
	var wid: String = str(current_city.get("world", ""))
	if wid == "" or not world_ids.has(wid):
		return
	var lists: Dictionary = SettingsStore.load_world_festivals(wid).get("lists", {})
	var ids: Array = lists.keys()
	ids.sort()
	var assigned: Array = current_city.get("festivals", [])
	for lid in ids:
		var box := CheckBox.new()
		box.text = "%s（%d）" % [str(lid), (lists[lid] as Array).size()]
		box.button_pressed = assigned.has(str(lid))
		box.toggled.connect(func(pressed: bool) -> void:
			if _form_syncing or current_city.is_empty():
				return
			var arr: Array = current_city.get("festivals", [])
			if pressed and not arr.has(str(lid)):
				arr.append(str(lid))
			elif not pressed and arr.has(str(lid)):
				arr.erase(str(lid))
			current_city["festivals"] = arr)
		fest_boxes.add_child(box)


func _fill_system_pick(pick: OptionButton, arr: Array, empty_label: String,
		current_id: String, unit: String) -> void:
	pick.clear()
	pick.add_item(empty_label, 0)
	pick.set_item_metadata(0, "")
	for i in arr.size():
		var e: Dictionary = arr[i]
		var eid := str(e.get("id", ""))
		var shown := eid if not eid.is_empty() else UiText.t("（未命名）")
		var offset := "0"
		if e.has("offset_minutes"):
			offset = str(int(e.get("offset_minutes", 0)))
		elif e.has("offset_days"):
			offset = str(int(e.get("offset_days", 0)))
		pick.add_item("%s（%s %s）" % [shown, offset, unit], 0)
		pick.set_item_metadata(i + 1, eid)
	var found := false
	for i in pick.item_count:
		if str(pick.get_item_metadata(i)) == current_id and not current_id.is_empty():
			pick.select(i)
			found = true
			break
	if not found:
		pick.select(0)


func _on_times_picked(index: int) -> void:
	if current_city.is_empty():
		return
	current_city["times"] = str(times_pick.get_item_metadata(index))


func _on_calendar_picked(index: int) -> void:
	if current_city.is_empty():
		return
	current_city["calendar"] = str(calendar_pick.get_item_metadata(index))


## 副历法（批B/批C：双历显示；空 = 不使用）。
func _on_alt_picked(index: int) -> void:
	if current_city.is_empty():
		return
	current_city["calendar_alt"] = str(alt_pick.get_item_metadata(index))



## 副历法下标格式（批K 批复 1b）：城市字段 alt_sub——日历面板每天下方标注另一历法的日期，
## 月首日显示月份名（如中国阴历的「正月」）。空 = 不显示。
func _sync_alt_sub() -> void:
	alt_sub_pick.clear()
	for cfg: Array in [["（不显示）", ""], ["汉字数字", "hanzi"], ["罗马数字", "roman"], ["阿拉伯数字", "arabic"]]:
		alt_sub_pick.add_item(UiText.t(str(cfg[0])), 0)
		alt_sub_pick.set_item_metadata(alt_sub_pick.item_count - 1, str(cfg[1]))
	var want := str(current_city.get("alt_sub", "hanzi"))
	var sel := 0
	for i in alt_sub_pick.item_count:
		if str(alt_sub_pick.get_item_metadata(i)) == want:
			sel = i
	alt_sub_pick.select(sel)


func _on_alt_sub_picked(index: int) -> void:
	if _form_syncing or current_city.is_empty():
		return
	current_city["alt_sub"] = str(alt_sub_pick.get_item_metadata(index))


func _on_city_name_changed(text: String) -> void:
	if _form_syncing or current_city_id.is_empty():
		return
	_ensure_loc_group("cities")[current_city_id] = text


## 经纬度输入框：只有锁定（以经纬度为准）时才回写；未锁定时输入框是换算结果的只读显示。
func _on_geo_spin_changed(_v: float) -> void:
	if _form_syncing or current_city.is_empty():
		return
	if str(current_city.get("anchor", ANCHOR_LATLONG)) != ANCHOR_MAP:
		current_city["long"] = _round2(long_spin.value)
		current_city["lati"] = _round2(lati_spin.value)
	map_view.queue_redraw()


## 「经纬度锁定」：按下 = 以输入框里的经纬度为准；松开 = 以图上位置为准（按当前经纬度落到图上，不跳位）。
func _on_anchor_toggled(pressed: bool) -> void:
	if _form_syncing or current_city.is_empty():
		return
	var wid := str(current_city.get("world", ""))
	if pressed:
		current_city["anchor"] = ANCHOR_LATLONG
		_set_status(UiText.t("已锁定经纬度：以输入框为准，城市在图上的位置随世界地图配置移动"))
	else:
		var uv := MapProjection.to_uv(float(current_city.get("lati", 0.0)),
				float(current_city.get("long", 0.0)), _map_cfg_for_world(wid))
		current_city["anchor"] = ANCHOR_MAP
		current_city["map_x"] = _round4(uv.x)
		current_city["map_y"] = _round4(uv.y)
		_set_status(UiText.t("已改回图上位置：调整 0° 经线、赤道或投影时城市不跑位，经纬度随之换算"))
	_update_geo_inputs()
	map_view.queue_redraw()


func _rebuild_dict_rows(parent: VBoxContainer, field: String, value_hint: String) -> void:
	_clear_children(parent)
	if current_city.is_empty():
		return
	var dict: Dictionary = current_city.get(field, {})
	for key in dict:
		var state := {"key": str(key)}
		parent.add_child(_make_dict_row(parent, field, state, value_hint))


func _make_dict_row(parent: VBoxContainer, field: String, state: Dictionary,
		value_hint: String) -> HBoxContainer:
	var dict: Dictionary = current_city.get(field, {})
	var box := HBoxContainer.new()
	var id_edit := LineEdit.new()
	id_edit.text = state.key
	id_edit.placeholder_text = "id"
	id_edit.custom_minimum_size = Vector2(120, 0)
	var value_edit := LineEdit.new()
	var value: Variant = dict.get(state.key, [])
	value_edit.text = _join_list(value)
	value_edit.placeholder_text = value_hint
	value_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	id_edit.text_changed.connect(func(t: String) -> void:
		var old: Variant = dict.get(state.key, [])
		dict.erase(state.key)
		dict[t] = old
		state.key = t)
	value_edit.text_changed.connect(func(t: String) -> void:
		dict[state.key] = _split_list(t))
	var del := Button.new()
	del.text = "✕"
	del.pressed.connect(func() -> void:
		dict.erase(state.key)
		_rebuild_dict_rows(parent, field, value_hint))
	box.add_child(id_edit)
	box.add_child(value_edit)
	box.add_child(del)
	return box


func _on_add_wallpaper() -> void:
	if current_city.is_empty():
		return
	_ensure_city_dict("wallpaper")[""] = []
	_rebuild_dict_rows(wall_rows, "wallpaper", UiText.t("壁纸路径，逗号分隔"))


func _on_add_effect() -> void:
	if current_city.is_empty():
		return
	_ensure_city_dict("effects")[""] = []
	_rebuild_dict_rows(effect_rows, "effects", UiText.t("效果标识，逗号分隔"))


func _ensure_city_dict(field: String) -> Dictionary:
	if not current_city.has(field) or typeof(current_city[field]) != TYPE_DICTIONARY:
		current_city[field] = {}
	return current_city[field]


# ———————— 历法页（批C：历法定义在世界、城市只引用；与世界页共用同一份世界文档）——————

## 规则历法的空骨架（切到「规则历法」类型时挂上；12 个月各 30 天起步）。
const _DEFAULT_RULES := {
	"anchor": {"y": 1, "m": 1, "d": 1, "g": {"y": 2000, "m": 1, "d": 1}},
	"months": [
		{"id": "m1", "days": 30}, {"id": "m2", "days": 30}, {"id": "m3", "days": 30},
		{"id": "m4", "days": 30}, {"id": "m5", "days": 30}, {"id": "m6", "days": 30},
		{"id": "m7", "days": 30}, {"id": "m8", "days": 30}, {"id": "m9", "days": 30},
		{"id": "m10", "days": 30}, {"id": "m11", "days": 30}, {"id": "m12", "days": 30},
	],
}


func _refresh_cal_picks() -> void:
	cal_world_pick.clear()
	for id in world_ids:
		var disp := _zh_name("worlds", id)
		cal_world_pick.add_item(UiText.f(FMT_ID_NAME, [id, disp]) if not disp.is_empty() else id, 0)
		cal_world_pick.set_item_metadata(cal_world_pick.item_count - 1, id)
	for i in cal_world_pick.item_count:
		if str(cal_world_pick.get_item_metadata(i)) == current_world_id:
			cal_world_pick.select(i)
			break
	_rebuild_cal_form()


func _cal_entry() -> Dictionary:
	var arr: Array = current_world.get("calendars", [])
	if cal_entry_idx < 0 or cal_entry_idx >= arr.size():
		return {}
	return arr[cal_entry_idx]


func _rebuild_cal_entry_pick() -> void:
	cal_entry_pick.clear()
	var arr: Array = current_world.get("calendars", [])
	var wa := str(current_world.get("anchor_calendar", ""))
	var wc := str(current_world.get("world_core", ""))
	for i in arr.size():
		var e: Dictionary = arr[i]
		var kind := UiText.t("规则历法") if e.has("rules") else UiText.t("公历锚定")
		var base := ""
		if str(e.get("id", "")) == wa:
			base = UiText.t("［世界锚定历］")
		if str(e.get("id", "")) == wc:
			base += UiText.t("［世界中核历］")
		cal_entry_pick.add_item("%s（%s）%s" % [str(e.get("id", "")), kind, base], 0)
		cal_entry_pick.set_item_metadata(i, i)
	if cal_entry_idx >= 0 and cal_entry_idx < arr.size():
		cal_entry_pick.select(cal_entry_idx)


func _select_cal_entry(idx: int) -> void:
	cal_entry_idx = idx
	_rebuild_cal_entry_pick()
	_rebuild_cal_form()
	_refresh_cal_gen()


func _rebuild_cal_form() -> void:
	_cal_syncing = true
	var e := _cal_entry()
	var has := not e.is_empty()
	cal_id_edit.editable = has
	cal_offset_spin.editable = has
	for s: SpinBox in [cal_ay_spin, cal_am_spin, cal_ad_spin, cal_gy_spin, cal_gm_spin, cal_gd_spin]:
		s.editable = has
	cal_del_btn.disabled = not has
	var locked := false
	if has:
		cal_id_edit.text = str(e.get("id", ""))
		cal_offset_spin.set_value_no_signal(float(int(e.get("offset_days", 0))))
		var rules = e.get("rules", null)
		var is_rules: bool = typeof(rules) == TYPE_DICTIONARY
		cal_kind_pick.clear()
		cal_kind_pick.add_item(UiText.t("公历锚定（差天数）"), 0)
		cal_kind_pick.add_item(UiText.t("规则历法（月表/插入月）"), 0)
		cal_kind_pick.select(1 if is_rules else 0)
		cal_base_check.set_pressed_no_signal(bool(e.get("anchor", false)))
		cal_core_check.set_pressed_no_signal(bool(e.get("core", false)))
		cal_base_check.disabled = false
		cal_core_check.disabled = false
		cal_offset_row.visible = not is_rules
		cal_anchor_row.visible = is_rules
		cal_months_section.visible = is_rules
		cal_inserts_section.visible = is_rules
		if is_rules:
			var r: Dictionary = rules
			var an: Dictionary = r.get("anchor", {})
			var g: Dictionary = an.get("g", {})
			cal_ay_spin.set_value_no_signal(float(int(an.get("y", 1))))
			cal_am_spin.set_value_no_signal(float(int(an.get("m", 1))))
			cal_ad_spin.set_value_no_signal(float(int(an.get("d", 1))))
			cal_gy_spin.set_value_no_signal(float(int(g.get("y", int(an.get("y", 1))))))
			cal_gm_spin.set_value_no_signal(float(int(g.get("m", int(an.get("m", 1))))))
			cal_gd_spin.set_value_no_signal(float(int(g.get("d", int(an.get("d", 1))))))
			_rebuild_cal_month_rows()
			_rebuild_cal_insert_rows()
		locked = is_rules and bool(e.get("anchor", false)) \
				and str(current_world.get("anchor_calendar", "")) == str(e.get("id", ""))
		cal_month_add.disabled = not has or locked
		cal_insert_add.disabled = not has or locked
		cal_gen_apply_btn.disabled = locked
	else:
		cal_id_edit.text = ""
		cal_base_check.set_pressed_no_signal(false)
		cal_core_check.set_pressed_no_signal(false)
		cal_month_add.disabled = true
		cal_insert_add.disabled = true
	_set_cal_table_locked(locked)
	_cal_syncing = false
	_update_cal_validity()


func _rebuild_cal_month_rows() -> void:
	_clear_children(cal_month_rows)
	var months: Array = _cal_entry().get("rules", {}).get("months", [])
	for m in months:
		var md: Dictionary = m
		cal_month_rows.add_child(_make_cal_spec_row("id", str(md.get("id", "")), md.get("days", 0),
			func(t: String) -> void:
				md["id"] = t
				_on_cal_touched(),
			func(v) -> void:
				if v != null:
					md["days"] = v
				_on_cal_touched(),
			func() -> void:
				months.erase(md)
				_rebuild_cal_month_rows()
				_update_cal_validity()))


func _rebuild_cal_insert_rows() -> void:
	_clear_children(cal_insert_rows)
	var inserts: Array = _cal_entry().get("rules", {}).get("inserts", [])
	for ins in inserts:
		var insd: Dictionary = ins
		cal_insert_rows.add_child(_make_cal_insert_row(insd,
			func() -> void:
				inserts.erase(insd)
				_rebuild_cal_insert_rows()
				_update_cal_validity()))


## 天数写法行（月份用）：id 输入 + 紧凑语法天数输入 + 删除。
func _make_cal_spec_row(id_ph: String, id_text: String, spec, on_id: Callable,
		on_spec: Callable, on_remove: Callable) -> HBoxContainer:
	var box := HBoxContainer.new()
	var id_edit := LineEdit.new()
	id_edit.text = id_text
	id_edit.placeholder_text = id_ph
	id_edit.custom_minimum_size = Vector2(130, 0)
	id_edit.text_changed.connect(func(t: String) -> void: on_id.call(t))
	var days_edit := LineEdit.new()
	days_edit.text = _spec_to_text(spec)
	days_edit.placeholder_text = "30 ｜ seq 10226 30,29,… ｜ expr …"
	days_edit.custom_minimum_size = Vector2(340, 0)
	days_edit.text_changed.connect(func(t: String) -> void: on_spec.call(_text_to_spec(t)))
	var del := Button.new()
	del.text = "✕"
	del.pressed.connect(on_remove)
	box.add_child(id_edit)
	box.add_child(days_edit)
	box.add_child(del)
	return box


func _make_cal_insert_row(ins: Dictionary, on_remove: Callable) -> HBoxContainer:
	var box := HBoxContainer.new()
	for cfg: Array in [["after", str(ins.get("after", "")), 110.0],
			["id", str(ins.get("id", "")), 110.0], ["when", str(ins.get("when", "1")), 150.0]]:
		var edit := LineEdit.new()
		edit.text = str(cfg[1])
		edit.placeholder_text = str(cfg[0])
		edit.custom_minimum_size = Vector2(int(cfg[2]), 0)
		var k := str(cfg[0])
		edit.text_changed.connect(func(t: String) -> void:
			ins[k] = t
			_on_cal_touched())
		box.add_child(edit)
	var days_edit := LineEdit.new()
	days_edit.text = _spec_to_text(ins.get("days", 0))
	days_edit.placeholder_text = "30 ｜ seq … ｜ expr …（0 = 缺席）"
	days_edit.custom_minimum_size = Vector2(240, 0)
	days_edit.text_changed.connect(func(t: String) -> void:
		var v = _text_to_spec(t)
		if v != null:
			ins["days"] = v
		_on_cal_touched())
	var del := Button.new()
	del.text = "✕"
	del.pressed.connect(on_remove)
	box.add_child(days_edit)
	box.add_child(del)
	return box


## 天数三写法 ↔ 紧凑文本（非法输入返回 null，行内保留旧值）。
static func _spec_to_text(spec) -> String:
	if typeof(spec) == TYPE_INT or typeof(spec) == TYPE_FLOAT:
		return str(int(spec))
	if typeof(spec) == TYPE_DICTIONARY:
		var d: Dictionary = spec
		if d.has("seq"):
			var nums := PackedStringArray()
			for x in d["seq"]:
				nums.append(str(int(x)))
			return "seq %d %s" % [int(d.get("from", 0)), ",".join(nums)]
		if d.has("expr"):
			return "expr " + str(d["expr"])
	return ""


static func _text_to_spec(t: String):
	t = t.strip_edges()
	if t.is_empty():
		return null
	if t.begins_with("seq"):
		var parts := t.substr(3).strip_edges().split(" ", false, 1)
		if parts.size() != 2 or not parts[0].is_valid_int():
			return null
		var seq: Array = []
		for s in parts[1].split(","):
			var sv := s.strip_edges()
			if not sv.is_valid_int():
				return null
			seq.append(int(sv))
		if seq.is_empty():
			return null
		return {"seq": seq, "from": int(parts[0])}
	if t.begins_with("expr"):
		var e := t.substr(4).strip_edges()
		return {"expr": e} if not e.is_empty() else null
	if t.is_valid_int() and int(t) >= 0:
		return int(t)
	return null


## 行内编辑的轻量反馈：只刷校验标签，不重建行（保持输入焦点）。
func _on_cal_touched() -> void:
	_update_cal_validity()


## 世界锚定历锁定（批J 批复）：月表/插入月不可改（行内输入一并禁用），直至取消勾选/换选。
func _set_cal_table_locked(locked: bool) -> void:
	for box: VBoxContainer in [cal_month_rows, cal_insert_rows]:
		for c in box.get_children():
			for cc in (c as Control).get_children():
				if cc is LineEdit:
					(cc as LineEdit).editable = not locked
				elif cc is Button:
					(cc as Button).disabled = locked


func _update_cal_validity() -> void:
	var e := _cal_entry()
	if e.is_empty() or not e.has("rules"):
		cal_validity.text = ""
		return
	var norm := CalendarRules.normalize(e["rules"])
	if norm.is_empty():
		cal_validity.text = UiText.t("✗ 规则非法——检查锚日、月表 id、from 与表达式（详情见输出面板）")
		return
	var mean := CalendarRules._mean_year_len(norm)
	# 公转偏差（批D 批复：只警告，不做可行性确认）——目标 = 公转周期折太阳日（批J：天体参数）
	var target := SettingsStore.orbital_year_solar(current_world)
	var dev := mean - target
	var dev_abs := absf(dev)
	var line := ""
	if dev_abs > 1.0:
		line = UiText.f("警告！目前历法与本世界的公转存在偏差：当前历法每年平均 %.2f 天，目标为 %.2f 天，相差 %.2f 天", [mean, target, dev])
	elif dev_abs > 0.005:
		line = UiText.f("偏差提示：当前历法每年平均 %.2f 天，目标为 %.2f 天，相差 %.2f 天（缓慢漂移，是否如此由设定决定）", [mean, target, dev])
	else:
		line = UiText.f("✓ 与本世界公转一致（年均 %.2f 天）", [mean])
	var roles := PackedStringArray()
	if bool(e.get("anchor", false)):
		roles.append(UiText.t("锚定历"))
	if bool(e.get("core", false)):
		roles.append(UiText.t("气候中核历") + UiText.f("（月长方差 %.2f / 上限 %.2f）",
				[SettingsStore.core_month_variance(norm), sqrt(mean) * 0.5]))
	if roles.size() > 0:
		line += "　[" + "、".join(roles) + "]"
	var is_locked := str(current_world.get("anchor_calendar", "")) == str(e.get("id", "")) \
			and bool(e.get("anchor", false))
	if is_locked:
		line += "　" + UiText.t("🔒 世界锚定历——月表/插入月/生成器已锁定（取消勾选或换选后可编辑）")
	cal_validity.text = line


func _on_cal_world_picked(index: int) -> void:
	_on_world_picked(index)  # 与世界页同一份文档


func _on_cal_entry_picked(index: int) -> void:
	_select_cal_entry(int(cal_entry_pick.get_item_metadata(index)))


func _on_cal_add() -> void:
	if current_world.is_empty():
		return
	current_world["calendars"].append({
		"id": "cal%d" % (current_world["calendars"].size() + 1), "offset_days": 0,
	})
	_select_cal_entry(current_world["calendars"].size() - 1)


func _on_cal_del() -> void:
	var e := _cal_entry()
	if e.is_empty():
		return
	var eid := str(e.get("id", ""))
	current_world["calendars"].erase(e)
	if str(current_world.get("anchor_calendar", "")) == eid:
		current_world["anchor_calendar"] = ""
	if str(current_world.get("world_core", "")) == eid:
		current_world["world_core"] = ""
	cal_entry_idx = -1
	_rebuild_cal_entry_pick()
	_rebuild_cal_form()
	_refresh_role_picks()


func _on_cal_id_changed(t: String) -> void:
	if _cal_syncing:
		return
	var e := _cal_entry()
	if e.is_empty():
		return
	e["id"] = t
	_rebuild_cal_entry_pick()


func _on_cal_kind_picked(index: int) -> void:
	if _cal_syncing:
		return
	var e := _cal_entry()
	if e.is_empty():
		return
	if index == 1:
		if not e.has("rules"):
			e["rules"] = _DEFAULT_RULES.duplicate(true)
	else:
		e.erase("rules")
	_rebuild_cal_form()


func _on_cal_offset_changed(v: float) -> void:
	if _cal_syncing:
		return
	var e := _cal_entry()
	if e.is_empty():
		return
	e["offset_days"] = int(v)


func _on_cal_anchor_changed() -> void:
	if _cal_syncing:
		return
	var r: Dictionary = _cal_entry().get("rules", {})
	if r.is_empty():
		return
	var an: Dictionary = r.get("anchor", {})
	an["y"] = int(cal_ay_spin.value)
	an["m"] = int(cal_am_spin.value)
	an["d"] = int(cal_ad_spin.value)
	an["g"] = {"y": int(cal_gy_spin.value), "m": int(cal_gm_spin.value), "d": int(cal_gd_spin.value)}
	r["anchor"] = an
	_update_cal_validity()


func _on_cal_month_add() -> void:
	var r: Dictionary = _cal_entry().get("rules", {})
	if r.is_empty():
		return
	if not r.has("months"):
		r["months"] = []
	r["months"].append({"id": "m%d" % (r["months"].size() + 1), "days": 30})
	_rebuild_cal_month_rows()
	_update_cal_validity()


## 天数生成器（批D 批复「运算逻辑 + 参数输入」）：选择目标（月/插入月）与模式，
## 由参数生成天数规则——固定 / 数列 / 闰月·公转式 / 闰月·周期 / 表达式。
func _on_cal_gen_mode_picked(index: int) -> void:
	cal_gen_mode = index
	var fixed := index == 0
	var seq := index == 1
	var leap := index == 2
	var cyc := index == 3
	var expr := index == 4
	cal_gen_fixed_row.visible = fixed
	cal_gen_seq_row.visible = seq
	cal_gen_leap_row.visible = leap
	cal_gen_cyc_row.visible = cyc
	cal_gen_expr_row.visible = expr


func _refresh_cal_gen() -> void:
	# 目标下拉：月 + 插入月 id；模式与参数按目标现值回填
	var ids := PackedStringArray()
	var names := PackedStringArray()
	var e := _cal_entry()
	if not e.is_empty():
		var rules: Dictionary = e.get("rules", {})
		for m in rules.get("months", []):
			ids.append(str(m.get("id", "")))
			names.append("%s（%s）" % [str(m.get("id", "")), _days_brief(m.get("days", null))])
		for ins in rules.get("inserts", []):
			ids.append(str(ins.get("id", "")))
			names.append("%s（闰 %s）" % [str(ins.get("id", "")), _days_brief(ins.get("days", null))])
	cal_gen_target_pick.clear()
	for i in ids.size():
		cal_gen_target_pick.add_item(names[i], 0)
		cal_gen_target_pick.set_item_metadata(i, ids[i])
	if ids.size() > 0:
		cal_gen_target_pick.select(0)
		_load_cal_gen_params(str(ids[0]))
	else:
		_load_cal_gen_params("")
	# 模式选项（只建一次）
	if cal_gen_mode_pick.item_count == 0:
		for m in ["固定天数", "数列", "闰月·公转式（400闰97）", "闰月·周期（每 N 年）", "表达式"]:
			cal_gen_mode_pick.add_item(UiText.t(str(m)), 0)
	cal_gen_mode_pick.select(clampi(cal_gen_mode, 0, 4))
	_on_cal_gen_mode_picked(cal_gen_mode)


## 天数摘要（下拉显示用）：固定数显示数字；数列/表达式显示「规则」。
static func _days_brief(spec: Variant) -> String:
	if typeof(spec) == TYPE_INT:
		return "%d 天" % spec
	if typeof(spec) == TYPE_FLOAT:
		return "%d 天" % int(round(spec))
	if typeof(spec) == TYPE_DICTIONARY:
		if (spec as Dictionary).has("seq"):
			var sq: Array = (spec as Dictionary)["seq"]
			return "%d 天×%d 循环" % [int(sq[0]), sq.size()]
		return "规则"
	return "?"


func _load_cal_gen_params(target_id: String) -> void:
	# 从目标现值反推模式与参数（生成器输出可无损回读；外来表达式落表达式模式）
	if target_id.is_empty():
		return
	var spec: Variant = null
	var e := _cal_entry()
	var rules: Dictionary = e.get("rules", {})
	for m in rules.get("months", []):
		if str(m.get("id", "")) == target_id:
			spec = m.get("days", null)
	for ins in rules.get("inserts", []):
		if str(ins.get("id", "")) == target_id:
			spec = ins.get("days", null)
	if spec == null:
		return
	if typeof(spec) == TYPE_INT or typeof(spec) == TYPE_FLOAT:
		# JSON 落盘往返会把整数月长变浮点（30.0）——固定天数回读必须两种类型都认
		cal_gen_mode = 0
		cal_gen_fixed_spin.set_value_no_signal(float(spec))
	elif typeof(spec) == TYPE_DICTIONARY and (spec as Dictionary).has("seq"):
		cal_gen_mode = 1
		var s: Dictionary = spec
		cal_gen_seq_from_spin.set_value_no_signal(float(int(s.get("from", 0))))
		var vals := PackedStringArray()
		for x in s.get("seq", []):
			vals.append(str(int(x)))
		cal_gen_seq_edit.text = ",".join(vals)
	elif typeof(spec) == TYPE_DICTIONARY and (spec as Dictionary).has("expr"):
		var s2 := str((spec as Dictionary)["expr"])
		# 回读：新算术式（批J）→ 旧三元式（仅识别存量数据；生成已不再产出）
		var re_x2 := RegEx.create_from_string("^([0-9]+) \\+ (-?[0-9]+) \\* int\\(\\(posmod\\(y, 4\\) == 0 and posmod\\(y, 100\\) != 0\\) or posmod\\(y, 400\\) == 0\\)$")
		var m_x2 := re_x2.search(s2)
		var re_c2 := RegEx.create_from_string("^([0-9]+) \\+ (-?[0-9]+) \\* int\\(posmod\\(y - ([0-9]+), ([0-9]+)\\) == 0\\)$")
		var m_c2 := re_c2.search(s2)
		var re_g := RegEx.create_from_string("^([0-9]+) if \\(posmod\\(y, 4\\) == 0 and posmod\\(y, 100\\) != 0\\) or posmod\\(y, 400\\) == 0 else ([0-9]+)$")
		var m_g := re_g.search(s2)
		var re_x := RegEx.create_from_string("^([0-9]+) \\+ int\\(\\(posmod\\(y, 4\\) == 0 and posmod\\(y, 100\\) != 0\\) or posmod\\(y, 400\\) == 0\\)$")
		var m_x := re_x.search(s2)
		var re_c := RegEx.create_from_string("^([0-9]+) if posmod\\(y - ([0-9]+), ([0-9]+)\\) == 0 else ([0-9]+)$")
		var m_c := re_c.search(s2)
		if m_x2 != null:
			cal_gen_mode = 2
			cal_gen_leap_x_spin.set_value_no_signal(float(int(m_x2.get_string(1))))
			cal_gen_leap_y_spin.set_value_no_signal(float(int(m_x2.get_string(1)) + int(m_x2.get_string(2))))
		elif m_c2 != null:
			cal_gen_mode = 3
			cal_gen_cyc_y_spin.set_value_no_signal(float(int(m_c2.get_string(1)) + int(m_c2.get_string(2))))
			cal_gen_cyc_from_spin.set_value_no_signal(float(int(m_c2.get_string(3))))
			cal_gen_cyc_n_spin.set_value_no_signal(float(int(m_c2.get_string(4))))
			cal_gen_cyc_x_spin.set_value_no_signal(float(int(m_c2.get_string(1))))
		elif m_g != null:
			cal_gen_mode = 2
			cal_gen_leap_x_spin.set_value_no_signal(float(int(m_g.get_string(1))))
			cal_gen_leap_y_spin.set_value_no_signal(float(int(m_g.get_string(2))))
		elif m_x != null:
			cal_gen_mode = 2
			cal_gen_leap_x_spin.set_value_no_signal(float(int(m_x.get_string(1))))
			cal_gen_leap_y_spin.set_value_no_signal(float(int(m_x.get_string(1)) + 1))
		elif m_c != null:
			cal_gen_mode = 3
			cal_gen_cyc_y_spin.set_value_no_signal(float(int(m_c.get_string(1))))
			cal_gen_cyc_from_spin.set_value_no_signal(float(int(m_c.get_string(2))))
			cal_gen_cyc_n_spin.set_value_no_signal(float(int(m_c.get_string(3))))
			cal_gen_cyc_x_spin.set_value_no_signal(float(int(m_c.get_string(4))))
		else:
			cal_gen_mode = 4
			cal_gen_expr_edit.text = s2
	_on_cal_gen_mode_picked(cal_gen_mode)


func _on_cal_gen_apply() -> void:
	var target := str(cal_gen_target_pick.get_item_metadata(
			clampi(cal_gen_target_pick.selected, 0, maxi(0, cal_gen_target_pick.item_count - 1))))
	if target.is_empty() or _cal_entry().is_empty():
		return
	if cal_gen_apply_btn.disabled:
		return  # 世界锚定历月表锁定（批J）
	var spec: Variant = null
	match cal_gen_mode:
		0:
			spec = int(cal_gen_fixed_spin.value)
		1:
			var seq: Array = []
			for s in cal_gen_seq_edit.text.split(","):
				var sv := s.strip_edges()
				if not sv.is_valid_int():
					_set_status(UiText.t("数列含非整数项——未生成"))
					return
				seq.append(int(sv))
			if seq.is_empty():
				_set_status(UiText.t("数列为空——未生成"))
				return
			spec = {"seq": seq, "from": int(cal_gen_seq_from_spin.value)}
		2:
			var x := int(cal_gen_leap_x_spin.value)
			var y := int(cal_gen_leap_y_spin.value)
			# ⚠ 4.7.2 Expression 三元式恒取首支（批J 探针实锤）——置闰一律算术式
			spec = {"expr": "%d + %d * int((posmod(y, 4) == 0 and posmod(y, 100) != 0) or posmod(y, 400) == 0)" % [x, y - x]}
		3:
			var cy := int(cal_gen_cyc_y_spin.value)
			var cf := int(cal_gen_cyc_from_spin.value)
			var cn := int(cal_gen_cyc_n_spin.value)
			var cx := int(cal_gen_cyc_x_spin.value)
			spec = {"expr": "%d + %d * int(posmod(y - %d, %d) == 0)" % [cx, cy - cx, cf, cn]}
		4:
			var ex := cal_gen_expr_edit.text.strip_edges()
			if ex.is_empty():
				_set_status(UiText.t("表达式为空——未生成"))
				return
			spec = {"expr": ex}
	var rules: Dictionary = _cal_entry().get("rules", {})
	for m in rules.get("months", []):
		if str(m.get("id", "")) == target:
			m["days"] = spec
	for ins in rules.get("inserts", []):
		if str(ins.get("id", "")) == target:
			ins["days"] = spec
	_rebuild_cal_month_rows()
	_rebuild_cal_insert_rows()
	_update_cal_validity()
	_refresh_cal_gen()
	_set_status(UiText.f("已为「%s」生成天数规则", [target]))


func _on_cal_insert_add() -> void:
	var r: Dictionary = _cal_entry().get("rules", {})
	if r.is_empty():
		return
	if not r.has("inserts"):
		r["inserts"] = []
	var months: Array = r.get("months", [])
	var after := str(months[0].get("id", "")) if not months.is_empty() else ""
	r["inserts"].append({"after": after, "id": "ins%d" % (r["inserts"].size() + 1), "when": "1", "days": 1})
	_rebuild_cal_insert_rows()
	_update_cal_validity()


# ———————— 节日页（批C：列表定义在世界、城市多选分配——香港双节日模式）——————

func _refresh_fest_worlds() -> void:
	fest_world_pick.clear()
	for id in world_ids:
		var disp := _zh_name("worlds", id)
		fest_world_pick.add_item(UiText.f(FMT_ID_NAME, [id, disp]) if not disp.is_empty() else id, 0)
		fest_world_pick.set_item_metadata(fest_world_pick.item_count - 1, id)
	if fest_world_id == "" and not world_ids.is_empty():
		fest_world_id = world_ids[0]
	for i in fest_world_pick.item_count:
		if str(fest_world_pick.get_item_metadata(i)) == fest_world_id:
			fest_world_pick.select(i)
			break


func _select_fest_world(id: String) -> void:
	_stash_open("fest:" + fest_world_id, fest_data)
	fest_world_id = id
	fest_list_id = ""
	var key := "fest:" + id
	if id == "":
		fest_data = {}
	elif _stash.has(key):
		fest_data = _stash[key]
		_stash.erase(key)
	else:
		fest_data = _load_doc(key)
		_snapshot(key, fest_data)
	_refresh_fest_worlds()
	_refresh_fest_lists()


func _refresh_fest_lists() -> void:
	_fest_syncing = true
	fest_list_pick.clear()
	var lists: Dictionary = fest_data.get("lists", {})
	var ids: Array = lists.keys()
	ids.sort()
	for lid in ids:
		var n: int = (lists[lid] as Array).size()
		fest_list_pick.add_item("%s（%d）" % [str(lid), n], 0)
		fest_list_pick.set_item_metadata(fest_list_pick.item_count - 1, str(lid))
	if not ids.has(fest_list_id):
		fest_list_id = str(ids[0]) if not ids.is_empty() else ""
	for i in fest_list_pick.item_count:
		if str(fest_list_pick.get_item_metadata(i)) == fest_list_id:
			fest_list_pick.select(i)
			break
	_fest_syncing = false
	_rebuild_fest_entries()


func _rebuild_fest_entries() -> void:
	_clear_children(fest_entry_rows)
	fest_list_id_edit.text = fest_list_id
	if fest_list_id == "":
		return
	var entries: Array = fest_data.get("lists", {}).get(fest_list_id, [])
	for e in entries:
		var ed: Dictionary = e
		fest_entry_rows.add_child(_make_fest_row(ed,
			func() -> void:
				entries.erase(ed)
				_refresh_fest_lists()))


## 节日条目行（批复：日历与月份用选框选择——cal=本世界历法下拉，mid=该历法月/插入月下拉）。
func _make_fest_row(e: Dictionary, on_remove: Callable) -> HBoxContainer:
	var box := HBoxContainer.new()
	var id_edit := LineEdit.new()
	id_edit.text = str(e.get("id", ""))
	id_edit.placeholder_text = "id"
	id_edit.custom_minimum_size = Vector2(150, 0)
	id_edit.text_changed.connect(func(t: String) -> void: e["id"] = t)
	box.add_child(id_edit)
	var w := SettingsStore.load_world(fest_world_id)
	var cal_pick := OptionButton.new()
	cal_pick.custom_minimum_size = Vector2(150, 0)
	var mid_pick := OptionButton.new()
	mid_pick.custom_minimum_size = Vector2(150, 0)
	var d_spin := SpinBox.new()
	d_spin.min_value = 1
	d_spin.max_value = 999
	d_spin.step = 1
	d_spin.value = float(int(e.get("d", 1)))
	d_spin.custom_minimum_size = Vector2(70, 0)
	# cal 下拉：本世界历法；切换时重建 mid 下拉（月/插入月 id）
	var base_dates: Array = SettingsStore.calendar_entries(w)
	cal_pick.clear()
	cal_pick.add_item(UiText.t("（未指定）"), 0)
	cal_pick.set_item_metadata(0, "")
	for bd in base_dates:
		var bid := str(bd.get("id", ""))
		cal_pick.add_item(bid, 0)
		cal_pick.set_item_metadata(cal_pick.item_count - 1, bid)
	_fill_fest_cal_pick(cal_pick, str(e.get("cal", "")))
	_fill_fest_mid_pick(mid_pick, w, str(e.get("cal", "")), str(e.get("mid", "")))
	cal_pick.item_selected.connect(func(index: int) -> void:
		e["cal"] = str(cal_pick.get_item_metadata(index))
		_fill_fest_mid_pick(mid_pick, w, str(e.get("cal", "")), str(e.get("mid", ""))))
	mid_pick.item_selected.connect(func(index: int) -> void:
		e["mid"] = str(mid_pick.get_item_metadata(index)))
	d_spin.value_changed.connect(func(v: float) -> void: e["d"] = int(v))
	var del := Button.new()
	del.text = "✕"
	del.pressed.connect(on_remove)
	box.add_child(cal_pick)
	box.add_child(mid_pick)
	box.add_child(d_spin)
	box.add_child(del)
	return box


func _fill_fest_cal_pick(pick: OptionButton, current: String) -> void:
	for i in pick.item_count:
		if str(pick.get_item_metadata(i)) == current:
			pick.select(i)
			return
	if pick.item_count > 0:
		pick.select(0)


## mid 下拉：所选历法的月 id + 插入月 id（历法非法时留空态）。
func _fill_fest_mid_pick(pick: OptionButton, w: Dictionary, cal_id: String, current: String) -> void:
	pick.clear()
	pick.add_item(UiText.t("（未指定）"), 0)
	pick.set_item_metadata(0, "")
	if cal_id.is_empty():
		if current.is_empty():
			pick.select(0)
		return
	var rules := SettingsStore.resolve_calendar_rules(w, cal_id)
	if rules.is_empty():
		if current.is_empty():
			pick.select(0)
		return
	var ids := PackedStringArray()
	for m in rules.months:
		ids.append(str(m.id))
	for ins in rules.inserts:
		ids.append(str(ins.id))
	var found := false
	for pid in ids:
		pick.add_item(pid, 0)
		pick.set_item_metadata(pick.item_count - 1, pid)
		if pid == current:
			pick.select(pick.item_count - 1)
			found = true
	if not found:
		if current.is_empty():
			pick.select(0)
		else:
			# 旧值不在可选集（历法改过）：保留为附加项，避免静默丢数据
			pick.add_item(current, 0)
			pick.set_item_metadata(pick.item_count - 1, current)
			pick.select(pick.item_count - 1)


func _on_fest_world_picked(index: int) -> void:
	_select_fest_world(str(fest_world_pick.get_item_metadata(index)))


func _on_fest_list_picked(index: int) -> void:
	if _fest_syncing:
		return
	fest_list_id = str(fest_list_pick.get_item_metadata(index))
	_rebuild_fest_entries()


func _on_fest_add() -> void:
	if fest_world_id == "":
		return
	var lists: Dictionary = fest_data.get("lists", {})
	var lid := "list"
	var k := 1
	while lists.has(lid):
		k += 1
		lid = "list%d" % k
	lists[lid] = []
	fest_data["lists"] = lists
	fest_list_id = lid
	_refresh_fest_lists()


func _on_fest_del() -> void:
	if fest_list_id == "":
		return
	fest_data.get("lists", {}).erase(fest_list_id)
	fest_list_id = ""
	_refresh_fest_lists()


func _on_fest_list_id_changed(t: String) -> void:
	if fest_list_id == "" or t.is_empty() or t == fest_list_id:
		return
	var lists: Dictionary = fest_data.get("lists", {})
	if lists.has(t) or not lists.has(fest_list_id):
		return
	lists[t] = lists[fest_list_id]
	lists.erase(fest_list_id)
	fest_list_id = t
	_fest_syncing = true
	_refresh_fest_lists()
	_fest_syncing = false


func _on_fest_entry_add() -> void:
	if fest_list_id == "":
		return
	var lists: Dictionary = fest_data.get("lists", {})
	if not lists.has(fest_list_id):
		lists[fest_list_id] = []
	var first_cal := ""
	var arr: Array = SettingsStore.calendar_entries(SettingsStore.load_world(fest_world_id))
	if not arr.is_empty():
		first_cal = str(arr[0].get("id", ""))
	lists[fest_list_id].append({"id": "", "cal": first_cal, "mid": "", "d": 1})
	_rebuild_fest_entries()


## 锚定历（批J 批复）：勾选 = 候选世界锚定历——绝对公历锚定口径 + 公转校准门槛
## （年均偏差 ≤ 0.1 太阳日/年）；门槛不过 → 回弹勾选并拒绝。月表锁定只作用于
## 世界页下拉选中的世界锚定历；多个锚定历可以并存。
func _on_cal_anchor_toggled(pressed: bool) -> void:
	if _cal_syncing or current_world.is_empty():
		return
	var e := _cal_entry()
	if e.is_empty():
		return
	if not pressed:
		e["anchor"] = false
		if str(current_world.get("anchor_calendar", "")) == str(e.get("id", "")):
			current_world["anchor_calendar"] = ""
		_refresh_role_picks()
		_update_cal_validity()
		return
	var norm := CalendarRules.normalize(e.get("rules", {}))
	var reason := ""
	if norm.is_empty():
		reason = UiText.t("规则非法——先修正月表/锚日/from/表达式")
	else:
		reason = SettingsStore.anchor_gate(current_world, norm)
	if not reason.is_empty():
		cal_base_check.set_pressed_no_signal(false)
		_set_status(UiText.f("「%s」不能设为锚定历：%s——已拒绝", [str(e.get("id", "")), reason]))
		return
	e["anchor"] = true
	_refresh_role_picks()
	_update_cal_validity()
	_set_status(UiText.f("「%s」已标记为锚定历（世界锚定历在世界页下拉选择）", [str(e.get("id", ""))]))


## 气候中核历（批J 批复）：无闰月；月长方差 ≤ √年长/2；与其他中核历月份数互异。
## 门槛不过 → 回弹勾选并拒绝。
func _on_cal_core_toggled(pressed: bool) -> void:
	if _cal_syncing or current_world.is_empty():
		return
	var e := _cal_entry()
	if e.is_empty():
		return
	if not pressed:
		e["core"] = false
		if str(current_world.get("world_core", "")) == str(e.get("id", "")):
			current_world["world_core"] = ""
		_refresh_role_picks()
		_update_cal_validity()
		return
	var norm := CalendarRules.normalize(e.get("rules", {}))
	var reason := ""
	if norm.is_empty():
		reason = UiText.t("规则非法——先修正月表/锚日/from/表达式")
	else:
		reason = SettingsStore.core_gate(current_world, norm, str(e.get("id", "")))
	if not reason.is_empty():
		cal_core_check.set_pressed_no_signal(false)
		_set_status(UiText.f("「%s」不能设为气候中核历：%s——已拒绝", [str(e.get("id", "")), reason]))
		return
	e["core"] = true
	_refresh_role_picks()
	_update_cal_validity()
	_set_status(UiText.f("「%s」已标记为气候中核历（世界中核历在世界页下拉选择）", [str(e.get("id", ""))]))


# ———————— 资源页（批D 批复：属性/引用/分组标记/守护删除）——————

func _refresh_res_worlds() -> void:
	res_world_pick.clear()
	for id in world_ids:
		var disp := _zh_name("worlds", id)
		res_world_pick.add_item(UiText.f(FMT_ID_NAME, [id, disp]) if not disp.is_empty() else id, 0)
		res_world_pick.set_item_metadata(res_world_pick.item_count - 1, id)
	if res_world_id == "" and not world_ids.is_empty():
		res_world_id = world_ids[0]
	for i in res_world_pick.item_count:
		if str(res_world_pick.get_item_metadata(i)) == res_world_id:
			res_world_pick.select(i)
			break
	_rebuild_res_rows()


func _select_res_world(id: String) -> void:
	res_world_id = id
	_refresh_res_worlds()


func _on_res_world_picked(index: int) -> void:
	_select_res_world(str(res_world_pick.get_item_metadata(index)))


func _rebuild_res_rows() -> void:
	_clear_children(res_rows)
	if res_world_id.is_empty():
		return
	var res: Dictionary = SettingsStore.load_world_resources(res_world_id)
	var tags: Dictionary = res.get("tags", {})
	for r in SettingsStore.resource_index(res_world_id):
		var kind := str(r["kind"])
		var rid := str(r["id"])
		var tkey := "%s:%s" % [kind, rid]
		var refs: Array = r["refs"]
		var refs_text := "—"
		if not refs.is_empty():
			var parts := PackedStringArray()
			for x in refs:
				parts.append("%s:%s" % [str(x["kind"]), str(x["id"])])
			refs_text = " ← " + "、".join(parts)
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		var key_lab := Label.new()
		key_lab.text = "%s  %s" % [kind, rid]
		key_lab.custom_minimum_size = Vector2(230, 0)
		var note_lab := Label.new()
		note_lab.text = str(r["note"])
		note_lab.custom_minimum_size = Vector2(130, 0)
		note_lab.add_theme_color_override("font_color", Color(0.55, 0.62, 0.72))
		var refs_lab := Label.new()
		refs_lab.text = refs_text
		refs_lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		refs_lab.add_theme_color_override("font_color", Color(0.55, 0.62, 0.72))
		var tags_edit := LineEdit.new()
		var tag_parts := PackedStringArray()
		for x in tags.get(tkey, []):
			tag_parts.append(str(x))
		tags_edit.text = "、".join(tag_parts)
		tags_edit.placeholder_text = "分组标记"
		tags_edit.custom_minimum_size = Vector2(170, 0)
		tags_edit.text_submitted.connect(func(t: String) -> void:
			SettingsStore.set_resource_tags(res_world_id, tkey, t.split("、"))
			_set_status(UiText.f("「%s」分组标记已保存", [rid])))
		var rn := Button.new()
		rn.text = "✎"
		rn.pressed.connect(_open_res_rename.bind(kind, rid))
		var del := Button.new()
		del.text = "🗑"
		del.disabled = kind == "city" or not refs.is_empty()
		del.tooltip_text = UiText.t("仅无引用的实体可删除")
		del.pressed.connect(func() -> void: _on_res_delete(kind, rid))
		row.add_child(key_lab)
		row.add_child(note_lab)
		row.add_child(refs_lab)
		row.add_child(tags_edit)
		row.add_child(rn)
		row.add_child(del)
		res_rows.add_child(row)


## 资源页重命名入口（bind 后缀参数，lambda 内不放 match）。
func _open_res_rename(kind: String, rid: String) -> void:
	match kind:
		"calendar":
			_open_rename("calendar", rid)
		"felist":
			_open_rename("felist", rid)
		"fentry":
			_open_rename("fentry", rid)
		"faction":
			_open_rename("faction", rid)
		"city":
			_open_rename("city", rid)


func _on_res_delete(kind: String, rid: String) -> void:
	var err: Error = ERR_INVALID_PARAMETER
	match kind:
		"calendar":
			err = SettingsStore.delete_calendar(res_world_id, rid)
		"felist":
			err = SettingsStore.delete_festival_list(res_world_id, rid)
		"fentry":
			err = SettingsStore.delete_festival_entry(res_world_id, rid)
		"faction":
			err = SettingsStore.delete_faction(res_world_id, rid)
	if err == OK:
		_set_status(UiText.f("已删除 %s（无引用实体）", [rid]))
		_rebuild_res_rows()
		_refresh_cal_picks()
		_refresh_fest_worlds()
	elif err == ERR_BUSY:
		_set_status(UiText.f("「%s」仍被引用——先解除引用（见引用列）再删除", [rid]))
	else:
		_set_status(UiText.f("删除失败（%d）", [err]))


func _save_fest_tab() -> void:
	if fest_world_id.is_empty():
		_set_status(UiText.t("没有可保存的世界节日"))
		return
	var wid := fest_world_id
	if not _save_key("fest:" + wid):
		return
	_save_zh_names_if_dirty()
	_refresh_fest_worlds()
	_select_fest_world(wid)
	_set_status(UiText.f("已保存 Worlds/%s.festivals.json 与本地化", [wid]))


# ———————— 本地化页（每语言一份数据：Localization/<语言>.yaml + 语言定义 .json）———————

func _refresh_loc_languages() -> void:
	loc_lang_pick.clear()
	for lang in SettingsStore.list_languages():
		var disp := SettingsStore.language_display_name(lang)
		loc_lang_pick.add_item(UiText.f(FMT_ID_NAME, [disp, lang]) if disp != lang else lang, 0)
		loc_lang_pick.set_item_metadata(loc_lang_pick.item_count - 1, lang)


func _select_loc_lang(lang: String) -> void:
	if lang == "zh":
		if _loc_lang != "zh":  # 从别的语言切回 zh
			_stash_open("loc:" + _loc_lang, _loc_lang_data)
		_loc_lang = lang
		_loc_lang_data = _zh_data  # zh 是显示名基准表：本地化页编辑 zh 就是编辑这一份
	else:
		if _loc_lang != "zh":
			_stash_open("loc:" + _loc_lang, _loc_lang_data)
		_loc_lang = lang
		var key := "loc:" + lang
		if _stash.has(key):
			_loc_lang_data = _stash[key]
			_stash.erase(key)
		else:
			var res := SettingsStore.load_localization_file(SettingsStore.loc_path(lang))
			_loc_lang_data = res.data
			for e in res.errors:
				_set_status(UiText.f("本地化文件 %s 警告：%s", [lang, e]))
			_snapshot(key, _loc_lang_data)
	for i in loc_lang_pick.item_count:
		if str(loc_lang_pick.get_item_metadata(i)) == lang:
			loc_lang_pick.select(i)
			break
	_loc_def = SettingsStore.load_language_def(lang)
	_sync_loc_def_form()
	_rebuild_loc_rows()


## 语言定义表单（名称 / 字体）回填。语言定义改动即改即存。
func _sync_loc_def_form() -> void:
	var was := _form_syncing
	_form_syncing = true
	loc_name_edit.text = str(_loc_def.get("name", ""))
	loc_font_edit.text = str(_loc_def.get("font", ""))
	_form_syncing = was
	_update_loc_preview()


func _on_loc_lang_picked(index: int) -> void:
	_select_loc_lang(str(loc_lang_pick.get_item_metadata(index)))


func _on_loc_name_changed(text: String) -> void:
	if _form_syncing:
		return
	_loc_def["name"] = text.strip_edges()
	SettingsStore.save_language_def(_loc_lang, _loc_def)
	_refresh_loc_languages()
	for i in loc_lang_pick.item_count:
		if str(loc_lang_pick.get_item_metadata(i)) == _loc_lang:
			loc_lang_pick.select(i)
			break


func _on_loc_font_changed(text: String) -> void:
	if _form_syncing:
		return
	_loc_def["font"] = text.strip_edges()
	SettingsStore.save_language_def(_loc_lang, _loc_def)
	_update_loc_preview()


func _on_loc_font_browse() -> void:
	_font_dialog.popup_centered(Vector2i(820, 560))


## 字体预览：用该语言的字体渲染（字体里没有的字回退到界面默认字体）。
func _update_loc_preview() -> void:
	loc_preview.text = UiText.t("字体预览：0123 ABC ქართული")
	var path := str(_loc_def.get("font", ""))
	var f := SettingsStore.language_font(_loc_lang)
	if f != null:
		loc_preview.add_theme_font_override("font", f)
	elif path.is_empty():
		loc_preview.remove_theme_font_override("font")
	else:
		loc_preview.remove_theme_font_override("font")
		_set_status(UiText.f("语言字体加载失败：%s", [path]))


func _on_lang_created() -> void:
	var lang := loc_new_lang_edit.text.strip_edges()
	if lang.is_empty():
		_set_status(UiText.t("请先输入新语言代码（如 en / ja）"))
		return
	if lang.contains("/") or lang.contains("\\") or lang.contains(".") or lang.contains(":"):
		_set_status(UiText.t("语言代码不能包含斜杠、冒号或句点"))
		return
	if SettingsStore.list_languages().has(lang):
		_set_status(UiText.f("语言 %s 已存在", [lang]))
		return
	SettingsStore.save_localization_file(SettingsStore.loc_path(lang), {"cities": {}, "worlds": {}})
	_refresh_loc_languages()
	_select_loc_lang(lang)
	loc_new_lang_edit.text = ""
	_set_status(UiText.f("已创建语言 %s（记得保存）", [lang]))


## 把界面语言（软件偏好）设为本地化页当前语言：主界面与编辑器都随之切换。
func _on_use_lang() -> void:
	var p := SettingsStore.load_preferences()
	p["ui_lang"] = _loc_lang
	SettingsStore.save_preferences(p)
	_apply_ui_language(_loc_lang)


## 日期/时间格式（批T 批复：上「本地化」标签页本体——不再需要呼出偏好/系统窗口）。
## 两行模板直接写全局偏好（user://preferences.json），主程序下次启动生效。
func _on_loc_fmt_changed(_t: String) -> void:
	var p := SettingsStore.load_preferences()
	p["date_format"] = loc_date_edit.text
	p["time_format"] = loc_time_edit.text
	SettingsStore.save_preferences(p)
	_show_fmt_preview()


## 预览：固定样例值套当前模板（与偏好窗口同款样例；占位符清单随预览展示）。
func _show_fmt_preview() -> void:
	var df := loc_date_edit.text.strip_edges()
	if df.is_empty():
		df = SettingsStore.DEFAULT_DATE_FORMAT
	var tf := loc_time_edit.text.strip_edges()
	if tf.is_empty():
		tf = SettingsStore.DEFAULT_TIME_FORMAT
	var wd := UiText.t("周一")
	var gz: String = AbsoluteCycles.ganzhi_from_unix(
			AbsoluteCycles.days_from_civil(2026, 11, 30) * 86400)["name"]
	var date_txt := AbsoluteCycles.format_date(df, 10226, 10, 24, UiText.f("%d月", [10]), wd, gz)
	var time_txt := AbsoluteCycles.format_time(tf, 15, 9, 3, UiText.t("下午"))
	loc_fmt_preview.text = UiText.f("预览：%s %s　｜　日期占位符 {y} {name} {m} {mm} {d} {dd} {wd} {gz}　｜　时间占位符 {H} {HH} {h12} {ampm} {m} {mm} {s} {ss}",
			[date_txt, time_txt])


## 把程序里的界面中文原文加进当前语言的 ui 组（已有的不动；留空 = 显示中文）。
func _on_loc_import() -> void:
	if _loc_lang == "zh":
		_set_status(UiText.t("中文是界面原文——措辞覆盖请用「系统本地化」窗口的添加/编辑"))
		return
	var added := _loc_import_sources()
	_rebuild_loc_rows()
	_set_status(UiText.f("已导入 %d 条界面字符串（键 = 中文原文；留空 = 显示中文）", [added]))


## 导入界面原文（返回新增条数；zh 措辞覆盖也走这里——批Q：窗口打开时自动补齐键清单）。
func _loc_import_sources() -> int:
	var srcs: Dictionary = UiText.scan_sources()
	var ui := _ensure_lang_group("ui")
	var added := 0
	for s in srcs:
		if not ui.has(s):
			ui[s] = ""
			added += 1
	return added


## 界面键分类（批Q 批复「分门别类」）：按来源文件归桶——本体菜单文案 / 编辑器代码 /
## 编辑器界面 / 参数与其他。分类是视图层的（yaml 的 ui 组保持扁平，键 = 中文原文）。
const LOC_BUCKETS := [
	["本体菜单与文案", ["main.gd", "main.tscn", "calendar_panel.gd", "calendar.tscn",
		"weather_icon.gd", "absolute_cycles.gd", "clock"]],
	["编辑器代码", ["settings_editor.gd"]],
	["编辑器界面", ["editor.tscn"]],
]


func _ui_bucket_of(file: String) -> String:
	for pair in LOC_BUCKETS:
		for frag in pair[1]:
			if file.contains(str(frag)):
				return str(pair[0])
	return "参数与其他"


func _ui_bucket_list() -> Array:
	return ["全部", "本体菜单与文案", "编辑器代码", "编辑器界面", "参数与其他"]


# ———————— 路线 SVG（FFV：外来命名空间承载关键帧+拓展数据；批N 批复）————————

func _ffv_export_text() -> String:
	var e := _current_phen()
	if e.is_empty():
		return ""
	return FfvRoutes.export_svg(_routes_of(e))


func _ffv_import_into_current(text: String) -> int:
	var e := _current_phen()
	if e.is_empty():
		return -1
	var routes: Array = FfvRoutes.import_svg(text)
	if routes.is_empty():
		return 0
	if typeof(e.get("routes")) != TYPE_ARRAY:
		e["routes"] = []
	var arr: Array = e["routes"]
	for r in routes:
		_route_ann_sync(r)
		arr.append(r)
	_normalize_phen_doc(phen_data)
	_update_route_info()
	_refresh_map_layers()
	return routes.size()


func _on_ffv_export_pick() -> void:
	var e := _current_phen()
	if e.is_empty():
		_set_status(UiText.t("先选择要导出的现象"))
		return
	if _routes_of(e).is_empty():
		_set_status(UiText.t("该现象没有路线可导出——先到「地图」页·现象层添加"))
		return
	_ffv_export_dialog.current_file = str(e.get("id", "routes")) + ".svg"
	_ffv_export_dialog.popup_centered(Vector2i(820, 560))


func _on_ffv_export(path: String) -> void:
	var svg := _ffv_export_text()
	if svg.is_empty():
		_set_status(UiText.t("该现象没有路线可导出"))
		return
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_set_status(UiText.f("写入失败：%s", [path]))
		return
	f.store_string(svg)
	f.close()
	_set_status(UiText.f("已导出 %d 条路线 → %s（ffv 命名空间携带 dur/w）",
			[_routes_of(_current_phen()).size(), path]))


func _on_ffv_import_pick() -> void:
	if _current_phen().is_empty():
		_set_status(UiText.t("先选择要导入路线的现象"))
		return
	_ffv_import_dialog.popup_centered(Vector2i(820, 560))


func _on_ffv_import(path: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_set_status(UiText.f("读取失败：%s", [path]))
		return
	var n := _ffv_import_into_current(f.get_as_text())
	f.close()
	if n < 0:
		_set_status(UiText.t("先选择要导入路线的现象"))
	elif n == 0:
		_set_status(UiText.t("未在该 SVG 里找到路线（需要 path 元素带 d 属性）"))
	else:
		_set_status(UiText.f("已导入 %d 条路线（记得保存当前页）", [n]))


# ———————— 系统本地化专用窗口（批L 批复：ui 组从本地化页剥离）————————

var ui_loc_win: Window = null
var ui_loc_lang_pick: OptionButton
var ui_loc_filter: LineEdit
var ui_loc_bucket_pick: OptionButton
var ui_loc_rows: VBoxContainer
var ui_loc_key_edit: LineEdit
var ui_loc_value_edit: LineEdit


func _on_ui_loc_open() -> void:
	if ui_loc_win == null:
		_build_ui_loc_window()
	if _loc_lang_data.is_empty():
		_select_loc_lang(_loc_lang)  # 语言数据惰性加载——避免在空表上编辑后存盘覆盖语言文件
	if _loc_import_sources() > 0:
		pass  # 打开即自动补齐全部界面原文键（批Q 批复：窗口不该是空白的）
	ui_loc_lang_pick.clear()
	for lang in SettingsStore.list_languages():
		var disp := SettingsStore.language_display_name(lang)
		ui_loc_lang_pick.add_item(UiText.f(FMT_ID_NAME, [disp, lang]) if disp != lang else lang, 0)
		ui_loc_lang_pick.set_item_metadata(ui_loc_lang_pick.item_count - 1, lang)
	for i in ui_loc_lang_pick.item_count:
		if str(ui_loc_lang_pick.get_item_metadata(i)) == _loc_lang:
			ui_loc_lang_pick.select(i)
			break
	ui_loc_bucket_pick.clear()
	for b in _ui_bucket_list():
		ui_loc_bucket_pick.add_item(b, 0)
	ui_loc_bucket_pick.select(0)
	_rebuild_ui_loc_rows()
	ui_loc_win.popup_centered()


func _build_ui_loc_window() -> void:
	ui_loc_win = Window.new()
	ui_loc_win.title = UiText.t("系统本地化（界面字符串 ui 组）")
	ui_loc_win.size = Vector2i(940, 620)
	ui_loc_win.close_requested.connect(func() -> void: ui_loc_win.hide())  # 右上角叉（批Q 修复）
	add_child(ui_loc_win)
	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_FULL_RECT)
	box.add_theme_constant_override("separation", 6)
	ui_loc_win.add_child(box)
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 6)
	ui_loc_lang_pick = OptionButton.new()
	ui_loc_lang_pick.item_selected.connect(func(idx: int) -> void:
		_select_loc_lang(str(ui_loc_lang_pick.get_item_metadata(idx)))
		_rebuild_ui_loc_rows())
	top.add_child(ui_loc_lang_pick)
	var import_btn := Button.new()
	import_btn.text = UiText.t("导入界面原文")
	import_btn.pressed.connect(func() -> void:
		_on_loc_import()
		_rebuild_ui_loc_rows())
	top.add_child(import_btn)
	ui_loc_filter = LineEdit.new()
	ui_loc_filter.placeholder_text = UiText.t("过滤键（子串）")
	ui_loc_filter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ui_loc_filter.text_changed.connect(func(_t: String) -> void: _rebuild_ui_loc_rows())
	top.add_child(ui_loc_filter)
	ui_loc_bucket_pick = OptionButton.new()
	ui_loc_bucket_pick.item_selected.connect(func(_idx: int) -> void: _rebuild_ui_loc_rows())
	top.add_child(ui_loc_bucket_pick)
	box.add_child(top)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(scroll)
	ui_loc_rows = VBoxContainer.new()
	ui_loc_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ui_loc_rows.add_theme_constant_override("separation", 4)
	scroll.add_child(ui_loc_rows)
	var add_row := HBoxContainer.new()
	add_row.add_theme_constant_override("separation", 6)
	ui_loc_key_edit = LineEdit.new()
	ui_loc_key_edit.placeholder_text = UiText.t("新键（界面中文原文）")
	ui_loc_key_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_row.add_child(ui_loc_key_edit)
	ui_loc_value_edit = LineEdit.new()
	ui_loc_value_edit.placeholder_text = UiText.t("译文（留空 = 显示中文）")
	ui_loc_value_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_row.add_child(ui_loc_value_edit)
	var add_btn := Button.new()
	add_btn.text = UiText.t("＋添加")
	add_btn.pressed.connect(func() -> void:
		var k := ui_loc_key_edit.text.strip_edges()
		if k.is_empty():
			return
		_ensure_lang_group(UiText.GROUP)[k] = ui_loc_value_edit.text
		ui_loc_key_edit.text = ""
		ui_loc_value_edit.text = ""
		_rebuild_ui_loc_rows())
	add_row.add_child(add_btn)
	box.add_child(add_row)
	var save_btn := Button.new()
	save_btn.text = UiText.t("保存本地化")
	save_btn.pressed.connect(_save_loc_tab)
	box.add_child(save_btn)


func _rebuild_ui_loc_rows() -> void:
	if ui_loc_win == null:
		return
	_clear_children(ui_loc_rows)
	var group := _ensure_lang_group(UiText.GROUP)
	var fl := ui_loc_filter.text.strip_edges()
	var bucket := "全部"
	if ui_loc_bucket_pick != null and ui_loc_bucket_pick.item_count > 0:
		bucket = ui_loc_bucket_pick.get_item_text(ui_loc_bucket_pick.selected)
	var srcs: Dictionary = UiText.scan_sources()  # key → "file:line"（分类依据）
	var keys: Array = []
	for key in group:
		var file := str(srcs.get(key, "")).get_slice(":", 0)
		if bucket != "全部" and _ui_bucket_of(file) != bucket:
			continue
		if not fl.is_empty() and not str(key).contains(fl):
			continue
		keys.append(str(key))
	for key in keys:
		ui_loc_rows.add_child(_make_ui_loc_row(key))
	var head := Label.new()
	head.text = UiText.f("%s 组：%d 条［分类：%s］（键 = 界面中文原文；留空译文 = 显示中文；改完用「保存本地化」落盘）",
			[UiText.GROUP, keys.size(), bucket])
	head.modulate = Color(0.75, 0.8, 0.88)
	ui_loc_rows.add_child(head)
	ui_loc_rows.move_child(head, 0)


## 三列格式（批R 批复）：本地化键名 | 翻译参照（界面中文原文全文） | 本地化译文。
func _make_ui_loc_row(key: String) -> HBoxContainer:
	var box := HBoxContainer.new()
	var key_label := Label.new()
	key_label.text = key
	key_label.tooltip_text = key
	key_label.custom_minimum_size = Vector2(170, 0)
	key_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	var ref_label := Label.new()  # 翻译参照：原文全文（换行显示，译者有确切参照）
	ref_label.text = key
	ref_label.tooltip_text = key
	ref_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ref_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ref_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	ref_label.modulate = Color(0.72, 0.78, 0.88)
	var value_edit := LineEdit.new()
	value_edit.text = str(_ensure_lang_group(UiText.GROUP).get(key, ""))
	value_edit.custom_minimum_size = Vector2(260, 0)
	value_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if _loc_lang != "zh":
		value_edit.placeholder_text = key  # 中文原文作参照
	value_edit.text_changed.connect(func(t: String) -> void:
		_ensure_lang_group(UiText.GROUP)[key] = t)
	var del := Button.new()
	del.text = "✕"
	del.pressed.connect(func() -> void:
		_ensure_lang_group(UiText.GROUP).erase(key)
		_rebuild_ui_loc_rows())
	box.add_child(key_label)
	box.add_child(ref_label)
	box.add_child(value_edit)
	box.add_child(del)
	return box


func _rebuild_loc_rows() -> void:
	_clear_children(loc_rows)
	var hidden := 0
	for group in _loc_lang_data:
		if typeof(_loc_lang_data[group]) != TYPE_DICTIONARY:
			continue  # 手改 yaml 里组值不是映射：跳过（批N 启动容错）
		if str(group) == UiText.GROUP:
			hidden += (_loc_lang_data[group] as Dictionary).size()
			continue  # ui 组在「系统本地化」窗口维护（批L 批复：本地化页只留命名组）
		var entries: Dictionary = _loc_lang_data[group]
		var section := VBoxContainer.new()
		section.add_theme_constant_override("separation", 4)
		var title := Label.new()
		title.text = "%s:" % str(group)
		title.modulate = Color(0.75, 0.8, 0.88)
		section.add_child(title)
		for key in entries:
			section.add_child(_make_loc_row(str(group), str(key)))
		loc_rows.add_child(section)
	if hidden > 0:
		var hint := Label.new()
		hint.text = UiText.f("界面字符串（ui 组，%d 条）已移至「系统本地化」窗口", [hidden])
		hint.modulate = Color(0.75, 0.8, 0.88)
		loc_rows.add_child(hint)


func _make_loc_row(group: String, key: String) -> HBoxContainer:
	var box := HBoxContainer.new()
	var key_label := Label.new()
	key_label.text = key
	key_label.tooltip_text = key
	if group == UiText.GROUP:
		key_label.custom_minimum_size = Vector2(320, 0)  # 界面原文较长
	else:
		key_label.custom_minimum_size = Vector2(200, 0)
	key_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	var value_edit := LineEdit.new()
	value_edit.text = str(_loc_lang_data[group].get(key, ""))
	value_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if _loc_lang != "zh":
		# 中文原文作参照：界面译文的键就是原文；显示名取 zh 表
		var ref := key if group == UiText.GROUP else _zh_name(group, key)
		if not ref.is_empty():
			value_edit.placeholder_text = ref
	value_edit.text_changed.connect(func(t: String) -> void:
		_loc_lang_data[group][key] = t)
	var del := Button.new()
	del.text = "✕"
	del.pressed.connect(func() -> void:
		_loc_lang_data[group].erase(key)
		_rebuild_loc_rows())
	box.add_child(key_label)
	box.add_child(value_edit)
	box.add_child(del)
	return box


func _on_loc_add() -> void:
	var group := loc_group_edit.text.strip_edges()
	var key := loc_key_edit.text.strip_edges()
	if group.is_empty() or key.is_empty():
		_set_status(UiText.t("添加本地化条目需要组名与键名"))
		return
	_ensure_lang_group(group)[key] = loc_value_edit.text
	loc_key_edit.text = ""
	loc_value_edit.text = ""
	_rebuild_loc_rows()


# ———————— 保存 / 放弃 ————————

func _on_save() -> void:
	match tabs.current_tab:
		0:
			_save_world_tab()
		1:
			_save_city_tab()
		2:
			# 历法页与世界页共用同一份世界文档（calendars[].rules 就在世界 JSON 里）
			_save_world_tab()
		3:
			_save_fest_tab()
		4:
			_save_fac_tab()
		5:
			pass  # 资源页：标记/删除/重命名均为即时操作，无页级保存
		6:
			_save_phen_tab()
		7:
			# 地图配置是当前世界文档的一部分（与「世界」页共用同一份草稿）；城市定点则点击即存
			_save_world_tab()
		8:
			_save_loc_tab()


## 把一份文档落盘：快照更新为已保存状态，清出暂存区。城市靠图上位置定位时先换算经纬度。
## 数据目录不可写时直接拒绝（m3.12 批复：装进受保护位置时给出明确出路而不是静默失败）。
func _save_key(key: String) -> bool:
	var data := _doc_data(key)
	if data.is_empty():
		return false
	if not SettingsStore.data_writable():
		_set_status(UiText.f("⚠ 数据目录不可写：%s（改动无法保存）——请把数据移到可写位置，或用 --data-dir=<路径> 指定", [SettingsStore.data_root()]))
		return false
	if _kind(key) == "city":
		_prepare_city_doc(data)
	var err := _doc_write(key, data)
	if err != OK:
		_set_status(UiText.f("保存失败（%d）：%s", [err, _doc_label(key)]))
		return false
	_snapshots[key] = data.duplicate(true)
	_stash.erase(key)
	# 内容包覆盖提示（m3.13）：包里有同名文件时，读取以包为准——散文件的这次保存会被遮住
	var shield := FfwPacks.winner_for(_doc_rel(key))
	if shield != "":
		_set_status(UiText.f("已保存到 data/，但内容包 %s 覆盖了同一文件（读取以包为准）", [shield.get_file()]))
	return true


func _save_world_tab() -> void:
	if current_world_id.is_empty():
		_set_status(UiText.t("没有可保存的世界"))
		return
	# 兜底（批D 批复）：历法规则非法（含锚日落在该历法不存在，如 14 月 35 日）→ 拒绝保存本页，
	# 其余页面不受影响；后续推广至所有参数输入。批J：角色门槛（锚定/中核）一并把守
	for bd in SettingsStore.calendar_entries(current_world):
		var rid := str(bd.get("id", ""))
		if typeof(bd.get("rules", null)) == TYPE_DICTIONARY:
			var norm := CalendarRules.normalize(bd["rules"])
			if norm.is_empty():
				_set_status(UiText.f("历法「%s」规则非法（锚日超出月长/月表/from/表达式错误）——本页拒绝保存，其余内容不受影响", [rid]))
				return
			if bool(bd.get("anchor", false)):
				var ag := SettingsStore.anchor_gate(current_world, norm)
				if not ag.is_empty():
					_set_status(UiText.f("历法「%s」不满足锚定历条件（%s）——本页拒绝保存", [rid, ag]))
					return
			if bool(bd.get("core", false)):
				var cg := SettingsStore.core_gate(current_world, norm, rid)
				if not cg.is_empty():
					_set_status(UiText.f("历法「%s」不满足气候中核历条件（%s）——本页拒绝保存", [rid, cg]))
					return
	# 天体参数（批复①）：潮汐锁定/半锁定暂拒绝，0.0.3 再议特殊历法
	if float(current_world.get("orbital_days", 0)) <= 0.0 \
			or float(current_world.get("rotation_days", 0.0)) == 0.0:
		_set_status(UiText.t("公转/自转参数非法（需正数；自转不可为 0）——本页拒绝保存"))
		return
	if SettingsStore.is_tidal_lock(current_world):
		_set_status(UiText.t("潮汐锁定/半锁定（|自转/公转| ∈ 0.8~1.25）暂不支持——0.0.3 再议特殊历法——本页拒绝保存"))
		return
	# 锚定历/中核历引用须有效且已勾选对应角色
	for fkey in ["anchor_calendar", "world_core"]:
		var fid := str(current_world.get(fkey, ""))
		if fid.is_empty():
			continue
		var want_role := "anchor" if fkey == "anchor_calendar" else "core"
		var ffound := false
		for bd in SettingsStore.calendar_entries(current_world):
			if str(bd.get("id", "")) == fid and bool(bd.get(want_role, false)):
				ffound = true
		if not ffound:
			_set_status(UiText.f("%s 指向无效或未勾选对应角色的历法「%s」——本页拒绝保存", [fkey, fid]))
			return
	var wid := current_world_id
	if not _save_key("world:" + wid):
		return
	_rederive_map_cities(wid)
	_save_zh_names_if_dirty()
	_refresh_worlds()
	_select_world(wid)
	_set_status(UiText.f("已保存 Worlds/%s.json 与本地化", [wid]))


func _save_city_tab() -> void:
	if current_city_id.is_empty():
		_set_status(UiText.t("没有可保存的城市"))
		return
	_ensure_loc_group("cities")[current_city_id] = name_edit.text
	# 城市靠图上位置定位、且所属世界就是当前世界时，经纬度来自地图配置草稿：把地图配置一并落盘
	if str(current_city.get("anchor", ANCHOR_LATLONG)) == ANCHOR_MAP \
			and str(current_city.get("world", "")) == current_world_id:
		_persist_map_config()
	var id := current_city_id
	if not _save_key("city:" + id):
		return
	# 孤立城市硬拦（批复 §五-10）：改属世界时该世界没有任何匹配月数的中核历 → 拒绝保存本次改动
	var wid := str(current_city.get("world", ""))
	if wid != "" and SettingsStore.list_world_ids().has(wid):
		var mc := 0
		var cc := SettingsStore.load_climate(id)
		if cc != null:
			mc = cc.months_count()
		var fr := SettingsStore.engine_frame(SettingsStore.load_world(wid), mc)
		if not bool(fr["match_ok"]):
			_set_status(UiText.f("孤立城市：「%s」的 %d 月 CSV 在世界「%s」没有匹配的气候中核历——拒绝保存改属", [id, mc, wid]))
			return
	SettingsStore.seed_standard_name("cities", id)  # 新城市的地名键补进所有标准语言（留空按回退链替补）
	_save_zh_names_if_dirty()
	_refresh_cities()
	_select_city(id)
	_set_status(UiText.f("已保存 Cities/%s.json 与本地化", [id]))


func _save_phen_tab() -> void:
	if phen_world_id.is_empty():
		_set_status(UiText.t("没有可保存的世界现象"))
		return
	_normalize_phen_doc(phen_data)  # 批M：life 整数 / 路线迁移 / ann 对齐
	var wid := phen_world_id
	if not _save_key("phen:" + wid):
		return
	_save_zh_names_if_dirty()
	_refresh_phen_worlds()
	_select_phen_world(wid)
	_set_status(UiText.f("已保存 Worlds/%s.phenomena.json 与本地化", [wid]))


# ———————— 地理因子（M4；五类中接替 0.0.3）————————

func _gf_list() -> Array:
	return gfac_data.get("factors", [])


func _rebuild_gf_rows() -> void:
	_clear_children(gf_rows)
	for entry in _gf_list():
		if typeof(entry) != TYPE_DICTIONARY:
			continue  # 损坏因子条目跳过（批N 启动容错）
		var d: Dictionary = entry
		gf_rows.add_child(_make_gf_row(d, func() -> void:
			(gfac_data["factors"] as Array).erase(d)
			_rebuild_gf_rows()))


func _make_gf_row(entry: Dictionary, on_remove: Callable) -> HBoxContainer:
	var box := HBoxContainer.new()
	var id_edit := LineEdit.new()
	id_edit.text = str(entry.get("id", ""))
	id_edit.placeholder_text = "id"
	id_edit.custom_minimum_size = Vector2(110, 0)
	id_edit.text_changed.connect(func(t: String) -> void: entry["id"] = t)
	var kind_pick := OptionButton.new()
	for pair in [["modify", "修饰"], ["scale", "伸缩"], ["buffer", "点缓冲"], ["drag", "点拖拽"], ["succession", "接替(0.0.3)"]]:
		kind_pick.add_item(UiText.t(str(pair[1])), 0)
		kind_pick.set_item_metadata(kind_pick.item_count - 1, str(pair[0]))
		if str(entry.get("kind", "modify")) == str(pair[0]):
			kind_pick.select(kind_pick.item_count - 1)
	kind_pick.item_selected.connect(func(idx: int) -> void:
		entry["kind"] = str(kind_pick.get_item_metadata(idx)))
	var targets_edit := LineEdit.new()
	targets_edit.text = JSON.stringify(_gfac_targets_norm(entry))
	targets_edit.placeholder_text = "targets JSON：{现象id:力度}（未列 = 0 无影响）"
	targets_edit.custom_minimum_size = Vector2(230, 0)
	targets_edit.text_changed.connect(func(t: String) -> void:
		var parsed = JSON.parse_string(t)
		if typeof(parsed) == TYPE_DICTIONARY:
			entry["targets"] = parsed)
	var sh: Dictionary = entry.get("shape", {}) if typeof(entry.get("shape")) == TYPE_DICTIONARY else {}
	var path_pick := OptionButton.new()
	path_pick.add_item(UiText.t("（内联 path）"), 0)
	path_pick.set_item_metadata(0, "")
	var pi2 := 1
	var cur_asset := str(sh.get("asset", ""))
	for a in _svg_list():
		if typeof(a) != TYPE_DICTIONARY or str(a.get("space", "")) != "deg":
			continue
		path_pick.add_item(str(a.get("id", "")), 0)
		path_pick.set_item_metadata(pi2, str(a.get("id", "")))
		if str(a.get("id", "")) == cur_asset:
			path_pick.select(pi2)
		pi2 += 1
	if cur_asset.is_empty():
		path_pick.select(0)
	path_pick.item_selected.connect(func(idx: int) -> void:
		var picked := str(path_pick.get_item_metadata(idx))
		if not entry.has("shape") or typeof(entry["shape"]) != TYPE_DICTIONARY:
			entry["shape"] = {"stroke_deg": 1.0}
		if picked.is_empty():
			entry["shape"].erase("asset")
		else:
			entry["shape"]["asset"] = picked)
	var power_edit := LineEdit.new()
	var pj := JSON.stringify(entry.get("power", {}))
	power_edit.text = pj
	power_edit.placeholder_text = "power JSON（按 kind）"
	power_edit.custom_minimum_size = Vector2(230, 0)
	power_edit.text_changed.connect(func(t: String) -> void:
		var parsed = JSON.parse_string(t)
		if typeof(parsed) == TYPE_DICTIONARY:
			entry["power"] = parsed)
	box.add_child(id_edit)
	box.add_child(kind_pick)
	box.add_child(targets_edit)
	box.add_child(path_pick)
	box.add_child(power_edit)
	var del := Button.new()
	del.text = "✕"
	del.pressed.connect(on_remove)
	box.add_child(del)
	return box


func _on_gf_add() -> void:
	if phen_world_id.is_empty():
		return
	var arr: Array = gfac_data.get("factors", [])
	arr.append({"id": "fac%d" % (arr.size() + 1), "kind": "buffer",
			"targets": {"ids": [], "groups": []}, "power": {"speed_mul": 0.5},
			"rand": {"mode": "normal", "strength": 0.3},
			"shape": {"path": "", "stroke_deg": 1.0}})
	gfac_data["factors"] = arr
	_rebuild_gf_rows()


func _on_gf_save() -> void:
	if current_world_id.is_empty():
		_set_status(UiText.t("没有选中世界"))
		return
	var res := SettingsStore.save_phenofactors(current_world_id, gfac_data)
	if res == OK:
		_set_status(UiText.f("已保存 %s.phenofactors.json（主程序「重新加载」后生效）", [current_world_id]))
	else:
		_set_status(UiText.t("地理因子保存失败（形状防御拒绝）"))


# ———————— 气候页（批K 补充批复：城市每月气候数据在编辑器内修改）——————

var clim_city_id := ""
var clim_order: Array = []   # 行序：[{key: String, values: Array[float]}]


func _refresh_clim_citys() -> void:
	clim_city_pick.clear()
	var ids := SettingsStore.list_city_ids()
	for id in ids:
		clim_city_pick.add_item(id, 0)
		clim_city_pick.set_item_metadata(clim_city_pick.item_count - 1, id)
	if ids.is_empty():
		clim_city_pick.add_item(UiText.t("（Climate/ 下没有城市 CSV）"), 0)
		clim_city_pick.set_item_disabled(0, true)


func _on_clim_city_picked(index: int) -> void:
	_select_clim_city(str(clim_city_pick.get_item_metadata(index)))


func _select_clim_city(id: String) -> void:
	clim_city_id = id
	clim_order.clear()
	if id != "":
		var cd := SettingsStore.load_climate(id)
		if cd != null:
			for key in cd.monthly:
				var arr: PackedFloat64Array = cd.monthly[key]
				var vals: Array = []
				for v in arr:
					vals.append(float(v))
				clim_order.append({"key": str(key), "values": vals})
	_rebuild_clim_rows()


func _clim_months() -> int:
	var n := 0
	for row in clim_order:
		n = maxi(n, (row["values"] as Array).size())
	return maxi(n, 1)


func _rebuild_clim_rows() -> void:
	_clear_children(clim_rows)
	var n := _clim_months()
	for row in clim_order:
		clim_rows.add_child(_make_clim_row(row, n,
				func() -> void:
					clim_order.erase(row)
					_rebuild_clim_rows()))


func _make_clim_row(row: Dictionary, months: int, on_remove: Callable) -> HBoxContainer:
	var box := HBoxContainer.new()
	var key_edit := LineEdit.new()
	key_edit.text = str(row["key"])
	key_edit.custom_minimum_size = Vector2(150, 0)
	key_edit.text_changed.connect(func(t: String) -> void: row["key"] = t)
	box.add_child(key_edit)
	var vals: Array = row["values"]
	while vals.size() < months:
		vals.append(NAN)
	for m in months:
		var cell := LineEdit.new()
		cell.text = "" if is_nan(float(vals[m])) else str(float(vals[m]))
		cell.custom_minimum_size = Vector2(64, 0)
		var mm := m
		cell.text_changed.connect(func(t: String) -> void:
			vals[mm] = float(t) if t.is_valid_float() else NAN)
		box.add_child(cell)
	var del := Button.new()
	del.text = "✕"
	del.pressed.connect(on_remove)
	box.add_child(del)
	return box


func _on_clim_add_row() -> void:
	clim_order.append({"key": "", "values": []})
	_rebuild_clim_rows()


func _on_clim_save() -> void:
	if clim_city_id.is_empty():
		_set_status(UiText.t("没有选中城市"))
		return
	var cd := SettingsStore.load_climate(clim_city_id)
	var src := cd.source_path if cd != null else ""
	if src.begins_with("ffw:"):
		_set_status(UiText.t("内容包来源的气候表不可直接保存——请编辑包文件或另存散文件"))
		return
	# 校验：键非空且唯一、月值必须全为数值
	var seen := {}
	for row in clim_order:
		var key := str(row["key"]).strip_edges()
		if key.is_empty():
			_set_status(UiText.t("存在空键行——补上键名再保存"))
			return
		if seen.has(key):
			_set_status(UiText.f("键行「%s」重复——改掉重复键再保存", [key]))
			return
		seen[key] = true
		for v in row["values"]:
			if typeof(v) == TYPE_FLOAT and is_nan(v):
				_set_status(UiText.f("键行「%s」存在空月值——补全或删除该行", [key]))
				return
	var lines := PackedStringArray()
	for row in clim_order:
		var parts := PackedStringArray([str(row["key"]).strip_edges()])
		for v in row["values"]:
			parts.append("%.4g" % float(v))
		lines.append(",".join(parts))
	var text := "\n".join(lines) + "\n"
	var f := FileAccess.open(src, FileAccess.WRITE)
	if f == null:
		_set_status(UiText.f("CSV 写入失败：%s", [src]))
		return
	f.store_string(text)
	f.close()
	_set_status(UiText.f("已保存 Climate/%s.csv（主程序菜单「重新加载」后生效）", [clim_city_id]))


func _save_loc_tab() -> void:
	if not _save_key("loc:" + _loc_lang):
		return
	_set_status(UiText.f("已保存 res://Localization/%s.yaml", [_loc_lang]))


## 保存全部未保存的文档（含暂存区）。顺序：世界（地图配置）→ 城市（图上位置换算经纬度）→ zh 名字 → 其余。
func _on_save_all() -> void:
	if _save_all():
		_set_status(UiText.t("已保存全部改动"))


func _save_all() -> bool:
	var ok := true
	var dirty := _dirty_keys()
	var worlds := []
	for key in dirty:
		if _kind(str(key)) == "world":
			worlds.append(str(key))
			ok = _save_key(str(key)) and ok
	for key in dirty:
		if _kind(str(key)) == "city":
			ok = _save_key(str(key)) and ok
	for wid in worlds:
		_rederive_map_cities(wid)
	ok = _save_zh_names_if_dirty() and ok
	for key in dirty:
		var kind := _kind(str(key))
		if kind == "world" or kind == "city":
			continue
		if str(key) == "loc:zh":
			continue
		ok = _save_key(str(key)) and ok
	# 前台文档按已保存的状态重载
	_refresh_worlds()
	_select_world(current_world_id)
	_refresh_cities()
	_select_city(current_city_id)
	_select_fest_world(fest_world_id)
	_select_fac_world(fac_world_id)
	_refresh_phen_worlds()
	_select_phen_world(phen_world_id)
	_refresh_loc_languages()
	_select_loc_lang(_loc_lang)
	return ok


func _save_zh_names_if_dirty() -> bool:
	if not _is_changed("loc:zh", _zh_data):
		return true
	return _save_key("loc:zh")


## 城市靠图上位置定位时：由所属世界的地图配置换算经纬度。
func _prepare_city_doc(cd: Dictionary) -> void:
	if str(cd.get("anchor", ANCHOR_LATLONG)) != ANCHOR_MAP:
		return
	var ll := MapProjection.from_uv(_map_xy(cd), _map_cfg_for_world(str(cd.get("world", ""))))
	cd["lati"] = _round2(ll.x)
	cd["long"] = _round2(ll.y)


## 某个世界的地图配置：是当前世界就取草稿（地图页上看到的就是它），否则取磁盘上的。
func _map_cfg_for_world(wid: String) -> Dictionary:
	if wid != "" and wid == current_world_id and not current_world.is_empty():
		return _map_cfg()
	return MapProjection.normalized(SettingsStore.load_world(wid).get("map", {}) if wid != "" else {})


## 只把地图配置写进磁盘上的世界文件（不动世界草稿的其它字段），并把快照里的 map 同步为已保存状态。
## 用于“点击即存”的城市定点：定点结果依赖当前的地图配置，两者必须一起落盘。
func _persist_map_config() -> void:
	if current_world_id.is_empty():
		return
	var key := "world:" + current_world_id
	var snap: Dictionary = _snapshots.get(key, {})
	if snap.has("map") and JSON.stringify(_map_cfg()) == JSON.stringify(snap["map"]):
		return  # 地图配置没有未保存的改动
	var disk := SettingsStore.load_world(current_world_id)
	disk["map"] = _map_cfg().duplicate(true)
	if SettingsStore.save_world(current_world_id, disk) != OK:
		_set_status(UiText.t("地图配置写盘失败"))
		return
	if snap.has("map"):
		snap["map"] = disk["map"]


## 世界的地图配置保存后：把该世界里靠图上位置定位的城市重新换算经纬度并落盘。
func _rederive_map_cities(wid: String) -> void:
	var cfg := _map_cfg_for_world(wid)
	for id in city_ids:
		var cd := SettingsStore.load_city(id)
		if str(cd.get("world", "")) != wid or str(cd.get("anchor", ANCHOR_LATLONG)) != ANCHOR_MAP:
			continue
		var old_lati: float = cd["lati"]
		var old_long: float = cd["long"]
		_prepare_city_doc(cd)
		if is_equal_approx(old_lati, float(cd["lati"])) and is_equal_approx(old_long, float(cd["long"])):
			continue
		if SettingsStore.save_city(id, cd) != OK:
			continue
		if _map_cities.has(id):
			_map_cities[id] = SettingsStore.load_city(id)
		_sync_geo_into_docs(id, cd)
	map_view.queue_redraw()


## 磁盘上的城市坐标变了（定点 / 重新换算）：同步到内存里同一份文档——
## 免得之后在「城市」页保存时把旧坐标盖回去；快照一起改是为了不吞掉那份文档里其它的未保存改动。
func _sync_geo_into_docs(id: String, cd: Dictionary) -> void:
	var key := "city:" + id
	var data := _doc_data(key)
	if data.is_empty() or not _snapshots.has(key):
		return
	for f in ["anchor", "map_x", "map_y", "lati", "long"]:
		data[f] = cd[f]
	var snap: Dictionary = _snapshots[key]
	for f in ["anchor", "map_x", "map_y", "lati", "long"]:
		snap[f] = cd[f]
	if id == current_city_id:
		_update_geo_inputs()


## 「放弃本页改动」：把当前页的文档恢复成磁盘上已保存的状态。
func _on_revert() -> void:
	var key := _tab_doc_key(tabs.current_tab)
	if key.ends_with(":") or not _snapshots.has(key) or not _is_changed(key, _doc_data(key)):
		return
	_suspend_stash = true
	_stash.erase(key)  # 暂存区里的旧版本一并清掉，否则重选文档时又把它捞回来
	match _kind(key):
		"world":
			_select_world(current_world_id)
		"city":
			_select_city(current_city_id)
		"phen":
			_select_phen_world(phen_world_id)
		"loc":
			if _loc_lang == "zh":
				_zh_data = _load_doc("loc:zh")
				_snapshot("loc:zh", _zh_data)
				_refresh_worlds()
				_refresh_cities()
				_refresh_phen_worlds()
				_select_loc_lang("zh")
			else:
				_select_loc_lang(_loc_lang)
	_suspend_stash = false
	_set_status(UiText.t("已放弃本页的改动"))


# ———————— 退出：脏检测 ————————

func _on_close_request() -> void:
	var dirty := _dirty_keys()
	if dirty.is_empty():
		get_tree().quit()
	else:
		_close_dialog.dialog_text = UiText.f("有 %d 处未保存改动。退出前如何处理？", [dirty.size()])
		_close_dialog.popup_centered()


func _save_all_then_quit() -> void:
	if _save_all():
		_clear_all_drafts()
		get_tree().quit()


func _discard_all_then_quit() -> void:
	_clear_all_drafts()
	get_tree().quit()


func _clear_all_drafts() -> void:
	for key in _draft_file_keys():
		_remove_draft(str(key))


# ———————— 界面语言 ————————

func _exit_tree() -> void:
	if _lock_owned:
		SettingsStore.release_editor_lock()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_sync_ui_language_from_disk()


## 主界面（或另一个编辑器）可能改过界面语言偏好：回到本窗口时对齐。
func _sync_ui_language_from_disk() -> void:
	var lang := str(SettingsStore.load_preferences().get("ui_lang", "zh"))
	if lang != UiText.language():
		_apply_ui_language(lang)


func _apply_ui_language(lang: String) -> void:
	_prefs_ui_lang = lang
	UiText.set_language(lang)
	SettingsStore.apply_ui_font(lang)
	UiText.install(self)
	get_window().title = UiText.t("设置编辑器 · 幻想气象局")
	_set_tab_titles()
	_fill_map_projection_pick()
	_fill_phen_picks()
	_map_dialog.title = UiText.t("选择世界参考图")
	_font_dialog.title = UiText.t("选择语言字体")
	_apply_dialog_texts()
	# 表单按内存里的文档整体重建（有未保存改动的文档原样保留）
	_refresh_worlds()
	_refresh_cities()
	_select_world(current_world_id)
	_select_city(current_city_id)
	_refresh_phen_worlds()
	_select_phen_world(phen_world_id)
	_refresh_loc_languages()
	_select_loc_lang(_loc_lang)
	_set_status(UiText.t("界面语言已切换"))


# ———————— 现象页 ————————

func _loc_value(group: String, key: String) -> String:
	return _zh_name(group, key)


## zh 名字字典（城市/世界/现象名）——主界面显示名来源。
func _ensure_loc_group(group: String) -> Dictionary:
	if not _zh_data.has(group) or typeof(_zh_data[group]) != TYPE_DICTIONARY:
		_zh_data[group] = {}
	return _zh_data[group]


## zh 表里的一个显示名（没有返回空串）。
func _zh_name(group: String, id: String) -> String:
	var g = _zh_data.get(group, {})
	return str(g.get(id, "")) if typeof(g) == TYPE_DICTIONARY else ""


## 本地化页当前语言字典。
func _ensure_lang_group(group: String) -> Dictionary:
	if not _loc_lang_data.has(group) or typeof(_loc_lang_data[group]) != TYPE_DICTIONARY:
		_loc_lang_data[group] = {}
	return _loc_lang_data[group]


func _fill_phen_picks() -> void:
	phen_shape_type_pick.clear()
	for pair in [["ellipse", "椭圆 ellipse"], ["svg", "SVG（km 资产）"]]:
		phen_shape_type_pick.add_item(UiText.t(pair[1]), 0)
		phen_shape_type_pick.set_item_metadata(phen_shape_type_pick.item_count - 1, pair[0])
	phen_shape_type_pick.select(0)
	phen_where_pick.clear()
	for pair in [["any", "任意 any"], ["land", "陆地 land"], ["sea", "海洋 sea"], ["coast", "海岸 coast"]]:
		phen_where_pick.add_item(UiText.t(pair[1]), 0)
		phen_where_pick.set_item_metadata(phen_where_pick.item_count - 1, pair[0])
	phen_where_pick.select(0)


func _refresh_phen_worlds() -> void:
	phen_world_pick.clear()
	for id in world_ids:
		var disp := _zh_name("worlds", id)
		phen_world_pick.add_item(UiText.f(FMT_ID_NAME, [id, disp]) if not disp.is_empty() else id, 0)
		phen_world_pick.set_item_metadata(phen_world_pick.item_count - 1, id)
	if world_ids.is_empty():
		phen_world_pick.add_item(UiText.t("（Worlds/ 下没有世界文件）"), 0)
		phen_world_pick.set_item_disabled(0, true)
	for i in phen_world_pick.item_count:
		if str(phen_world_pick.get_item_metadata(i)) == phen_world_id:
			phen_world_pick.select(i)
			break


func _select_phen_world(id: String) -> void:
	_stash_open("phen:" + phen_world_id, phen_data)
	phen_world_id = id
	var key := "phen:" + id
	if id == "":
		phen_data = {}
	elif _stash.has(key):
		phen_data = _stash[key]
		_stash.erase(key)
	else:
		phen_data = _load_doc(key)
		_snapshot(key, phen_data)
	_normalize_phen_doc(phen_data)  # 批M：读取即整备（保存后固化）
	_refresh_phen_pick()
	_refresh_map_layers()


func _on_phen_world_picked(index: int) -> void:
	_select_phen_world(str(phen_world_pick.get_item_metadata(index)))


func _phen_list() -> Array:
	return phen_data.get("phenomena", [])


func _current_phen() -> Dictionary:
	var arr := _phen_list()
	if phen_index >= 0 and phen_index < arr.size():
		var e: Variant = arr[phen_index]
		return e if typeof(e) == TYPE_DICTIONARY else {}  # 损坏条目=空现象（批N 启动容错）
	return {}


func _refresh_phen_pick() -> void:
	phen_pick.clear()
	var arr := _phen_list()
	for i in arr.size():
		var ev: Dictionary = arr[i] if typeof(arr[i]) == TYPE_DICTIONARY else {}
		var eid := str(ev.get("id", ""))
		var disp := _loc_value("phenomena", eid)
		var shown := eid if not eid.is_empty() else UiText.t("（未命名）")
		phen_pick.add_item(UiText.f(FMT_ID_NAME, [shown, disp]) if not disp.is_empty() else shown, 0)
		phen_pick.set_item_metadata(i, i)
	if arr.is_empty():
		phen_pick.add_item(UiText.t("（该世界暂无气候现象）"), 0)
		phen_pick.set_item_disabled(0, true)
		phen_index = -1
	else:
		if phen_index < 0 or phen_index >= arr.size():
			phen_index = 0
		phen_pick.select(phen_index)
	for i in phen_world_pick.item_count:
		if str(phen_world_pick.get_item_metadata(i)) == phen_world_id:
			phen_world_pick.select(i)
			break
	_select_phen_entry()


func _on_phen_picked(index: int) -> void:
	phen_index = index
	# 批AA 全链路勘误：正在编辑的现象 = 地图现象层的编辑对象（画路线不再画到别的现象上）
	_map_mphen = index
	if _map_layer_phen:
		_refresh_map_layers()
	_select_phen_entry()


func _select_phen_entry() -> void:
	var e := _current_phen()
	var enabled := not e.is_empty()
	for c in [phen_name_edit, phen_shape_rand_spin, phen_shape_asset_pick, phen_scale_spin, phen_speed_spin, phen_shape_type_pick,
			phen_axis_a_spin, phen_axis_b_spin, phen_th_spin, phen_tl_spin, phen_rb_spin,
			phen_cd_spin, phen_dur_min_spin, phen_dur_max_spin, phen_lat_min_spin,
			phen_lat_max_spin, phen_where_pick, phen_season_a_spin, phen_season_b_spin,
			phen_p_spin, phen_attack_spin, phen_decay_spin, phen_sus_lvl_spin,
			phen_release_spin, clim_add_btn, clim_save_btn, rel_add_btn]:
		if c is LineEdit or c is SpinBox:
			c.editable = enabled
		else:
			c.disabled = not enabled
	phen_del_btn.disabled = not enabled
	_clear_children(rel_rows)
	if e.is_empty():
		phen_name_edit.text = ""
		return
	var was := _form_syncing
	_form_syncing = true
	var _gf := gfac_data
	_form_syncing = was
	phen_shape_rand_spin.value = float(e.get("shape_rand_km", 0.0))
	phen_scale_spin.value = float(e.get("scale_km", 1000.0))
	phen_speed_spin.value = float(e.get("speed_kmh", 10.0))
	var shape: Dictionary = e.get("shape", {}) if typeof(e.get("shape")) == TYPE_DICTIONARY else {}
	phen_shape_asset_pick.clear()
	phen_shape_asset_pick.add_item(UiText.t("（选 km 资产）"), 0)
	phen_shape_asset_pick.set_item_metadata(0, "")
	var pai := 1
	for a in _svg_list():
		if typeof(a) != TYPE_DICTIONARY or str(a.get("space", "")) != "km":
			continue
		phen_shape_asset_pick.add_item(str(a.get("id", "")), 0)
		phen_shape_asset_pick.set_item_metadata(pai, str(a.get("id", "")))
		if str(a.get("id", "")) == str(shape.get("asset", "")):
			phen_shape_asset_pick.select(pai)
		pai += 1
	var stype := str(shape.get("type", "ellipse"))
	for i in phen_shape_type_pick.item_count:
		if str(phen_shape_type_pick.get_item_metadata(i)) == stype:
			phen_shape_type_pick.select(i)
			break
	var axes: Array = shape.get("axes_km", [1000.0, 400.0])
	phen_axis_a_spin.value = float(axes[0]) if axes.size() > 0 else 1000.0
	phen_axis_b_spin.value = float(axes[1]) if axes.size() > 1 else 400.0
	var rules: Dictionary = e.get("rules", {})
	phen_th_spin.value = float(rules.get("temp_high", 0.0))
	phen_tl_spin.value = float(rules.get("temp_low", 0.0))
	phen_rb_spin.value = float(rules.get("rain_bias", 0.0))
	phen_cd_spin.value = float(rules.get("cloud", 0.0))
	var dur: Array = e.get("duration_hours", [48.0, 96.0])
	phen_dur_min_spin.value = float(dur[0]) if dur.size() > 0 else 48.0
	phen_dur_max_spin.value = float(dur[1]) if dur.size() > 1 else 96.0
	var origin: Dictionary = e.get("origin", {})
	phen_lat_min_spin.value = float(origin.get("lat_min", -30.0))
	phen_lat_max_spin.value = float(origin.get("lat_max", 30.0))
	var where := str(origin.get("where", "any"))
	for i in phen_where_pick.item_count:
		if str(phen_where_pick.get_item_metadata(i)) == where:
			phen_where_pick.select(i)
			break
	var season: Array = origin.get("season", [1, 12])
	phen_season_a_spin.value = float(season[0]) if season.size() > 0 else 1.0
	phen_season_b_spin.value = float(season[1]) if season.size() > 1 else 12.0
	phen_p_spin.value = float(origin.get("p_per_day", 0.05))
	var life_n := WeatherEngine.life_norm(e.get("life", {}) if typeof(e.get("life")) == TYPE_DICTIONARY else {})
	phen_attack_spin.set_value_no_signal(float(life_n["attack"]))
	phen_decay_spin.set_value_no_signal(float(life_n["decay"]))
	phen_sus_lvl_spin.set_value_no_signal(float(life_n["sustain"]))
	phen_release_spin.set_value_no_signal(float(life_n["release"]))
	_sync_adsr_widget(life_n)
	_rebuild_rel_rows()
	_update_route_info()
	_form_syncing = was


## ADSR 可视化组件（批M：命中城市后的强度包络。A/D/R 整数小时、S 0..256 整数；
## 延音 = 寿命余量；组件 life_hours 取持续时长均值）。
func _adsr_widget() -> AdsrEnvelope:
	if adsr_widget == null:
		adsr_widget = AdsrEnvelope.new()
		adsr_widget.custom_minimum_size = Vector2(420, 130)
		($Root/Column/Tabs/PhenTab/PhenScroll/PhenForm/LifeSection/AdsrHost as Control).add_child(adsr_widget)
		adsr_widget.changed.connect(_on_adsr_changed)
	return adsr_widget


func _sync_adsr_widget(life: Dictionary) -> void:
	var w := _adsr_widget()
	var e := _current_phen()
	var dur: Array = e.get("duration_hours", [48.0, 96.0]) if not e.is_empty() else [48.0, 96.0]
	var dmin := float(dur[0]) if dur.size() > 0 else 48.0
	var dmax := float(dur[1]) if dur.size() > 1 else dmin
	w.life_hours = int(round(maxf(1.0, (dmin + dmax) * 0.5)))
	w.attack = int(life.get("attack", 12))
	w.decay = int(life.get("decay", 12))
	w.sustain = clampi(int(life.get("sustain", 154)), 0, 256)
	w.release = int(life.get("release", 24))
	w.queue_redraw()


func _on_adsr_changed() -> void:
	if _form_syncing:
		return
	var e := _current_phen()
	if e.is_empty():
		return
	var w := _adsr_widget()
	e["life"] = {"attack": int(w.attack), "decay": int(w.decay),
			"sustain": int(w.sustain), "release": int(w.release)}
	_form_syncing = true
	phen_attack_spin.set_value_no_signal(float(w.attack))
	phen_decay_spin.set_value_no_signal(float(w.decay))
	phen_sus_lvl_spin.set_value_no_signal(float(w.sustain))
	phen_release_spin.set_value_no_signal(float(w.release))
	_form_syncing = false


func _phen_set_life(key: String, v: float) -> void:
	var e := _current_phen()
	if _form_syncing or e.is_empty():
		return
	if not e.has("life") or typeof(e["life"]) != TYPE_DICTIONARY:
		e["life"] = {"attack": 12, "decay": 12, "sustain": 154, "release": 24}
	e["life"][key] = int(round(v))
	_sync_adsr_widget(e["life"])


## 现象页路线信息行（批M 折中关键帧：路线列表 + 逐点时长/偏差在「地图」页编辑）。
func _update_route_info() -> void:
	var e := _current_phen()
	if e.is_empty():
		route_info_label.text = UiText.t("运动路线：—（先创建现象）")
		return
	var routes: Array = e.get("routes", []) if typeof(e.get("routes")) == TYPE_ARRAY else []
	if routes.is_empty():
		route_info_label.text = UiText.t("运动路线：无（静止团块，出生纬度带随机）——到「地图」页·现象层添加路线")
		return
	var tot := 0.0
	for r in routes:
		if typeof(r) != TYPE_DICTIONARY:
			continue
		var ann: Array = r.get("ann", []) if typeof(r.get("ann")) == TYPE_ARRAY else []
		for k in ann.size() - 1:
			if typeof(ann[k]) == TYPE_DICTIONARY:
				tot += float(ann[k].get("dur", 0.0))
	route_info_label.text = UiText.f(
			"运动路线 %d 条（加权多路径；已标注时长合计 %.0f 小时，未标注段按速度推导）——到「地图」页·现象层编辑",
			[routes.size(), tot])


## —— 路线/因子数据的整备与换算（批M 折中关键帧；地图图层共用） ——

## 现象文档整备：life 迁移整数小时/S256；旧 path_keyframes → 单条路线；routes[].ann 对齐顶点。
func _normalize_phen_doc(data: Dictionary) -> void:
	if typeof(data.get("phenomena")) != TYPE_ARRAY:
		return
	for e in data["phenomena"]:
		if typeof(e) != TYPE_DICTIONARY:
			continue  # 手改/旧草稿里的损坏条目：跳过，不崩启动（批N 启动容错）
		var phen: Dictionary = e
		if typeof(phen.get("life")) == TYPE_DICTIONARY:
			phen["life"] = WeatherEngine.life_norm(phen["life"])
		if typeof(phen.get("routes")) != TYPE_ARRAY:
			phen["routes"] = []
		var routes: Array = phen["routes"]
		if routes.is_empty():
			var kf_src: Array = phen.get("path_keyframes", [])
			if kf_src.size() >= 2:
				var parts := PackedStringArray()
				for kff in kf_src:
					parts.append("%.4f,%.4f" % [float(kff.get("x", 0.0)), float(kff.get("y", 0.0))])
				routes.append({"d": "M " + " L ".join(parts), "weight": 1.0})
			phen.erase("path_keyframes")
		for r in routes:
			if typeof(r) == TYPE_DICTIONARY:
				_route_ann_sync(r)


## ann 顶点数对齐：已有标注才补齐/裁剪；空 = 旧数据，留给引擎按速度等速推导。
func _route_ann_sync(route: Dictionary) -> void:
	var verts: PackedVector2Array = WeatherEngine._parse_route_verts(str(route.get("d", "")))["verts"]
	var ann_v: Variant = route.get("ann")
	var ann: Array = ann_v if typeof(ann_v) == TYPE_ARRAY else []
	if ann.is_empty():
		route["ann"] = ann
		return
	while ann.size() < verts.size():
		ann.append({"dur": 24, "w": 0})
	while ann.size() > verts.size():
		ann.pop_back()
	route["ann"] = ann


## 地图窗编辑时把 ann 补齐成显式标注（时长按 speed_kmh 等速推导）——用户一旦在地图上
## 编辑该路线，时长即归用户所有。
func _route_ann_backfill(route: Dictionary, speed_kmh: float) -> void:
	var cfg := _map_cfg()
	var verts: PackedVector2Array = WeatherEngine._parse_route_verts(str(route.get("d", "")))["verts"]
	var ann_v: Variant = route.get("ann")
	var ann: Array = ann_v if typeof(ann_v) == TYPE_ARRAY else []
	if ann.is_empty():
		for k in verts.size():
			var dur := 0.0
			if k < verts.size() - 1:
				dur = _ed_seg_km(verts[k], verts[k + 1], cfg) / maxf(0.5, speed_kmh)
			ann.append({"dur": ceili(dur), "w": 0})
	while ann.size() < verts.size():
		ann.append({"dur": 24, "w": 0})
	while ann.size() > verts.size():
		ann.pop_back()
	route["ann"] = ann


func _ed_seg_km(a_norm: Vector2, b_norm: Vector2, cfg: Dictionary) -> float:
	var la := _route_norm_to_ll(a_norm, cfg)
	var lb := _route_norm_to_ll(b_norm, cfg)
	return la.distance_to(lb) * 111.32


## 因子 targets 整备（批M：{现象id: 力度} 字典；旧 ids/groups → 每个 id 力度 1.0）。
func _gfac_targets_norm(entry: Dictionary) -> Dictionary:
	var tv: Variant = entry.get("targets")
	var src: Dictionary = tv if typeof(tv) == TYPE_DICTIONARY else {}
	var out := {}
	var legacy := false
	for k in src:
		if str(k) == "ids" or str(k) == "groups":
			legacy = true
			continue
		var v: Variant = src[k]
		if typeof(v) == TYPE_FLOAT or typeof(v) == TYPE_INT:
			out[str(k)] = float(v)
	if legacy:
		for id in src.get("ids", []):
			out[str(id)] = 1.0
	return out


func _normalize_gfac_doc(data: Dictionary) -> void:
	if typeof(data.get("factors")) != TYPE_ARRAY:
		return
	for e in data["factors"]:
		if typeof(e) != TYPE_DICTIONARY:
			continue  # 损坏条目跳过（批N 启动容错）
		var f: Dictionary = e
		f["targets"] = _gfac_targets_norm(f)


func _phen_set(key: String, v) -> void:
	var e := _current_phen()
	if not _form_syncing and not e.is_empty():
		e[key] = v


func _phen_set_rule(key: String, v) -> void:
	var e := _current_phen()
	if _form_syncing or e.is_empty():
		return
	if not e.has("rules") or typeof(e["rules"]) != TYPE_DICTIONARY:
		e["rules"] = {}
	e["rules"][key] = v


func _phen_set_shape(key: String, v) -> void:
	var e := _current_phen()
	if _form_syncing or e.is_empty():
		return
	if not e.has("shape") or typeof(e["shape"]) != TYPE_DICTIONARY:
		e["shape"] = {"type": "ellipse", "axes_km": [1000.0, 400.0]}
	e["shape"][key] = v


func _phen_set_axis(idx: int, v: float) -> void:
	var e := _current_phen()
	if _form_syncing or e.is_empty():
		return
	_phen_set_shape("axes_km", e.get("shape", {}).get("axes_km", [1000.0, 400.0]))
	var axes: Array = e["shape"]["axes_km"]
	while axes.size() < 2:
		axes.append(1000.0)
	axes[idx] = v


func _phen_set_duration(idx: int, v: float) -> void:
	var e := _current_phen()
	if _form_syncing or e.is_empty():
		return
	if not e.has("duration_hours") or typeof(e["duration_hours"]) != TYPE_ARRAY:
		e["duration_hours"] = [48.0, 96.0]
	while (e["duration_hours"] as Array).size() < 2:
		(e["duration_hours"] as Array).append(0.0)
	e["duration_hours"][idx] = v


func _phen_set_origin(key: String, v) -> void:
	var e := _current_phen()
	if _form_syncing or e.is_empty():
		return
	if not e.has("origin") or typeof(e["origin"]) != TYPE_DICTIONARY:
		e["origin"] = {}
	e["origin"][key] = v


func _phen_set_origin_season(idx: int, v: int) -> void:
	var e := _current_phen()
	if _form_syncing or e.is_empty():
		return
	_phen_set_origin("season", e.get("origin", {}).get("season", [1, 12]))
	var season: Array = e["origin"]["season"]
	while season.size() < 2:
		season.append(1)
	season[idx] = v


func _on_shape_type_picked(index: int) -> void:
	_phen_set_shape("type", str(phen_shape_type_pick.get_item_metadata(index)))


func _on_where_picked(index: int) -> void:
	_phen_set_origin("where", str(phen_where_pick.get_item_metadata(index)))


func _on_phen_name_changed(text: String) -> void:
	var e := _current_phen()
	if _form_syncing or e.is_empty():
		return
	_ensure_loc_group("phenomena")[str(e.get("id", ""))] = text


# —— 批AA：试运行（实例过境与包络强度；0.0.3「天气预报」的机制基底）——

var trial_win: Window = null
var trial_report: Label = null
var trial_year_spin: SpinBox = null
var trial_month_spin: SpinBox = null
var trial_city_pick: OptionButton = null


func _on_trial_open() -> void:
	if trial_win == null:
		_build_trial_win()
	trial_win.popup_centered()


func _build_trial_win() -> void:
	trial_win = Window.new()
	trial_win.title = UiText.t("试运行（实例过境与包络强度）")
	trial_win.size = Vector2i(620, 560)
	trial_win.visible = false  # 仅按钮呼出
	trial_win.close_requested.connect(func() -> void: trial_win.hide())
	add_child(trial_win)
	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_FULL_RECT)
	box.add_theme_constant_override("separation", 6)
	trial_win.add_child(box)
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 6)
	var cy_l := Label.new()
	cy_l.text = UiText.t("城市")
	top.add_child(cy_l)
	trial_city_pick = OptionButton.new()
	trial_city_pick.custom_minimum_size = Vector2(150, 0)
	for cid in SettingsStore.list_city_ids():
		trial_city_pick.add_item(cid, 0)
		trial_city_pick.set_item_metadata(trial_city_pick.item_count - 1, cid)
		if cid == "myksolonia":
			trial_city_pick.select(trial_city_pick.item_count - 1)
	if trial_city_pick.selected < 0 and trial_city_pick.item_count > 0:
		trial_city_pick.select(0)
	top.add_child(trial_city_pick)
	var y_l := Label.new()
	y_l.text = UiText.t("年")
	top.add_child(y_l)
	trial_year_spin = SpinBox.new()
	trial_year_spin.min_value = 1
	trial_year_spin.max_value = 100000
	trial_year_spin.value = 10241
	top.add_child(trial_year_spin)
	var m_l := Label.new()
	m_l.text = UiText.t("月")
	top.add_child(m_l)
	trial_month_spin = SpinBox.new()
	trial_month_spin.min_value = 1
	trial_month_spin.max_value = 12
	trial_month_spin.value = 6
	top.add_child(trial_month_spin)
	var run_btn := Button.new()
	run_btn.text = UiText.t("运行")
	run_btn.pressed.connect(_trial_run)
	top.add_child(run_btn)
	box.add_child(top)
	var hint := Label.new()
	hint.text = UiText.t("对当前选中的现象试运行：逐日显示覆盖（●）与释放尾（◦）及其包络强度——口径与主程序日场一致")
	hint.modulate = Color(0.72, 0.78, 0.88)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(hint)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(scroll)
	trial_report = Label.new()
	trial_report.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	trial_report.text = ""
	scroll.add_child(trial_report)


## 试运行：以主程序同款装配重建引擎（保存过的数据），跑逐日包络时间线并出报告。
func _trial_run() -> void:
	var e := _current_phen()
	if e.is_empty() or current_world_id.is_empty():
		_set_status(UiText.t("先选择世界与现象，再试运行"))
		return
	var city_id := ""
	if trial_city_pick != null and trial_city_pick.selected >= 0:
		city_id = str(trial_city_pick.get_item_metadata(trial_city_pick.selected))
	if city_id.is_empty():
		_set_status(UiText.t("先选择城市"))
		return
	var cd := SettingsStore.load_climate(city_id)
	var city_d := SettingsStore.load_city(city_id)
	var world := SettingsStore.load_world(current_world_id)
	var frame := SettingsStore.engine_frame(world, cd.months_count())
	frame["phenomena"] = SettingsStore.load_phenomena(current_world_id).get("phenomena", [])
	frame["factors"] = SettingsStore.load_phenofactors(current_world_id).get("factors", [])
	var sa := SettingsStore.load_svg_assets(current_world_id)
	var amap := {}
	for a in sa.get("assets", []):
		if typeof(a) == TYPE_DICTIONARY:
			amap[str(a.get("id", ""))] = a
	frame["svg_assets"] = amap
	var eng := WeatherEngine.new(cd, current_world_id, world, city_d, frame)
	var pid := str(e.get("id", ""))
	var tl: Dictionary = eng.phenomenon_month_timeline(
			int(trial_year_spin.value), int(trial_month_spin.value), pid)
	var lines := PackedStringArray()
	if not bool(tl.get("found", false)):
		lines.append(UiText.t("（未找到该现象——先保存现象页）"))
	elif int(tl.get("hit_days", 0)) == 0:
		lines.append(UiText.t("（无命中——检查季窗/纬度带/路线是否画过）"))
	else:
		lines.append(UiText.f("命中 %d 天 · 峰值 %.0f%% · 首 %d → 末 %d",
				[int(tl["hit_days"]), float(tl["peak_env"]) * 100.0,
				int(tl["first_day"]), int(tl["last_day"])]))
	for en in tl.get("entries", []):
		if float(en["env"]) <= 0.003:
			continue
		lines.append(UiText.f("d%-2d %s 包络 %d%%",
				[int(en["day"]),
				UiText.t("●覆盖") if bool(en["covered"]) else UiText.t("◦释放尾"),
				int(round(float(en["env"]) * 100.0))]))
	trial_report.text = "
".join(lines)
	if int(tl.get("hit_days", 0)) == 0:
		_set_status(UiText.t("试运行完成：本月无命中（见试运行窗口的诊断行）"))


func _on_phen_created() -> void:
	var id := phen_new_id.text.strip_edges()
	if phen_world_id.is_empty():
		_set_status(UiText.t("请先选择世界"))
		return
	if id.is_empty():
		_set_status(UiText.t("请先输入新现象 ID"))
		return
	if id.contains("/") or id.contains("\\") or id.contains(":") or id.contains("."):
		_set_status(UiText.t("ID 不能包含斜杠、冒号或句点"))
		return
	for e in _phen_list():
		if str(e.get("id", "")) == id:
			_set_status(UiText.f("现象 %s 已存在", [id]))
			return
	if not phen_data.has("phenomena") or typeof(phen_data["phenomena"]) != TYPE_ARRAY:
		phen_data["phenomena"] = []
	phen_data["phenomena"].append({
		"id": id, "scale_km": 1000.0, "speed_kmh": 10.0,
		"shape": {"type": "ellipse", "axes_km": [1000.0, 400.0]},
		"rules": {"temp_high": 0.0, "temp_low": 0.0, "rain_bias": 0.0, "cloud": 0.0},
		"duration_hours": [48.0, 96.0],
		"routes": [],
		"life": {"attack": 12, "decay": 12, "sustain": 154, "release": 24},
		"origin": {"lat_min": -30.0, "lat_max": 30.0, "where": "any", "season": [1, 12], "p_per_day": 0.05},
		"relations": [],
	})
	phen_index = _phen_list().size() - 1
	_refresh_phen_pick()
	phen_new_id.text = ""
	_set_status(UiText.f("已创建现象 %s（记得保存）", [id]))


func _on_phen_deleted() -> void:
	var arr := _phen_list()
	if phen_index < 0 or phen_index >= arr.size():
		return
	arr.remove_at(phen_index)
	phen_index = -1
	_refresh_phen_pick()


func _rebuild_rel_rows() -> void:
	_clear_children(rel_rows)
	var e := _current_phen()
	if e.is_empty():
		return
	var arr: Array = e.get("relations", [])
	if typeof(e.get("relations")) != TYPE_ARRAY:
		arr = []
	for entry in arr:
		if typeof(entry) != TYPE_DICTIONARY:
			continue  # 损坏条目跳过（批N 启动容错）
		var d: Dictionary = entry
		rel_rows.add_child(_make_rel_row(d, func() -> void:
			(e["relations"] as Array).erase(d)
			_rebuild_rel_rows()))


func _make_rel_row(entry: Dictionary, on_remove: Callable) -> HBoxContainer:
	var box := HBoxContainer.new()
	var type_pick := OptionButton.new()
	for pair in [["exclusive", "互斥 exclusive"], ["succession", "接续 succession"], ["ally", "促进 ally"]]:
		type_pick.add_item(UiText.t(pair[1]), 0)
		type_pick.set_item_metadata(type_pick.item_count - 1, pair[0])
	var cur := str(entry.get("type", "exclusive"))
	for i in type_pick.item_count:
		if str(type_pick.get_item_metadata(i)) == cur:
			type_pick.select(i)
			break
	type_pick.item_selected.connect(func(idx: int) -> void:
		entry["type"] = str(type_pick.get_item_metadata(idx)))
	var with_edit := LineEdit.new()
	var parts := PackedStringArray()
	for x in entry.get("with", []):
		parts.append(str(x))
	with_edit.text = ", ".join(parts)
	with_edit.placeholder_text = UiText.t("对方现象ID，逗号分隔")
	with_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	with_edit.text_changed.connect(func(t: String) -> void:
		entry["with"] = _split_list(t))
	var del := Button.new()
	del.text = "✕"
	del.pressed.connect(on_remove)
	box.add_child(type_pick)
	box.add_child(with_edit)
	box.add_child(del)
	return box


func _on_rel_add() -> void:
	var e := _current_phen()
	if e.is_empty():
		return
	if not e.has("relations") or typeof(e["relations"]) != TYPE_ARRAY:
		e["relations"] = []
	e["relations"].append({"type": "exclusive", "with": []})
	_rebuild_rel_rows()


# ———————— 地图页：参考图 + 投影 + 经纬范围；城市定点（点击即存 / 拖动标记）——————
## 地图配置（image / projection / lon_span / lat_top / lat_bottom / center_long）挂在**当前世界文档**上，
## 与「世界」页共用同一份草稿：改动进内存，「保存当前页」落盘。
## 画布：参考图放在一圈经度的世界条带里；图片不覆盖的经度是空位。可拖动平移、滚轮缩放；
## 橙色的 0° 经线与赤道可以直接拖；城市标记可以拖（松手即存）。

## 当前世界的地图配置（可写引用——改它就是改世界草稿）。
func _map_cfg() -> Dictionary:
	if current_world.is_empty():
		return MapProjection.normalized({})
	if typeof(current_world.get("map")) != TYPE_DICTIONARY:
		current_world["map"] = MapProjection.normalized({})
	return current_world["map"]


## 一整圈经度等于几个图片宽度（整圈图 = 1）。
func _map_period() -> float:
	return 360.0 / float(_map_cfg().get("lon_span", 360.0))


func _build_map_tab() -> void:
	_fill_map_projection_pick()
	_sync_map_controls()
	_map_import_copy = bool(SettingsStore.load_preferences().get("map_import_copy", true))
	map_import_check.set_pressed_no_signal(_map_import_copy)
	_map_dialog = FileDialog.new()
	_map_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE  # 选已有的图片（默认是保存模式，按钮会变成 Save）
	_map_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_map_dialog.title = UiText.t("选择世界参考图")
	_map_dialog.filters = PackedStringArray([UiText.t("*.png ; PNG 图片"),
			UiText.t("*.jpg ; JPEG 图片"), UiText.t("*.webp ; WebP 图片")])
	_map_dialog.file_selected.connect(_on_map_file)
	add_child(_map_dialog)
	map_import_check.toggled.connect(_on_map_import_toggled)
	_font_dialog = FileDialog.new()
	_font_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_font_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_font_dialog.title = UiText.t("选择语言字体")
	_font_dialog.filters = PackedStringArray([UiText.t("*.ttf ; TrueType 字体"), UiText.t("*.otf ; OpenType 字体")])
	_font_dialog.file_selected.connect(func(path: String) -> void:
		loc_font_edit.text = path
		_on_loc_font_changed(path))  # 赋值不触发 text_changed：手动走一次保存
	add_child(_font_dialog)
	# 导出城市（含地名 yaml 等，m3.10 批复：文件层面直接共享）
	_export_dialog = FileDialog.new()
	_export_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_export_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_export_dialog.title = UiText.t("选择导出文件夹")
	_export_dialog.dir_selected.connect(_on_city_export)
	add_child(_export_dialog)
	# .ffw 内容包（m3.13 批复）：导出选定内容为单文件包 / 导入包进 data/ffmods/
	_ffw_export_dialog = FileDialog.new()
	_ffw_export_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_ffw_export_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_ffw_export_dialog.title = UiText.t("导出内容包 (.ffw)")
	_ffw_export_dialog.filters = PackedStringArray([UiText.t("*.ffw ; 内容包 (.ffw)")])
	_ffw_export_dialog.file_selected.connect(_on_city_export_ffw)
	add_child(_ffw_export_dialog)
	_ffw_import_dialog = FileDialog.new()
	_ffw_import_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_ffw_import_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_ffw_import_dialog.title = UiText.t("导入内容包 (.ffw)")
	_ffw_import_dialog.filters = PackedStringArray([UiText.t("*.ffw ; 内容包 (.ffw)")])
	_ffw_import_dialog.file_selected.connect(_on_ffw_import)
	add_child(_ffw_import_dialog)
	city_export_btn.pressed.connect(func() -> void:
		if current_city_id.is_empty():
			_set_status(UiText.t("请先选择要导出的城市"))
			return
		_export_dialog.popup_centered(Vector2i(820, 560)))
	ffw_export_btn.pressed.connect(func() -> void:
		if current_city_id.is_empty():
			_set_status(UiText.t("请先选择要导出的城市"))
			return
		_ffw_export_dialog.current_file = current_city_id + ".ffw"
		_ffw_export_dialog.popup_centered(Vector2i(820, 560)))
	ffw_import_btn.pressed.connect(func() -> void:
		_ffw_import_dialog.popup_centered(Vector2i(820, 560)))
	# 路线 SVG（FFV）导入/导出对话框
	_ffv_export_dialog = FileDialog.new()
	_ffv_export_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_ffv_export_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_ffv_export_dialog.title = UiText.t("导出路线 SVG")
	_ffv_export_dialog.filters = PackedStringArray([UiText.t("*.svg ; SVG 路线（FFV）")])
	_ffv_export_dialog.file_selected.connect(_on_ffv_export)
	add_child(_ffv_export_dialog)
	_ffv_import_dialog = FileDialog.new()
	_ffv_import_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_ffv_import_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_ffv_import_dialog.title = UiText.t("导入路线 SVG")
	_ffv_import_dialog.filters = PackedStringArray([UiText.t("*.svg ; SVG 路线（FFV）")])
	_ffv_import_dialog.file_selected.connect(_on_ffv_import)
	add_child(_ffv_import_dialog)
	# 开发辅助：FF_MAP_IMAGE=<图片路径> 启动时自动加载参考图
	var env_map := OS.get_environment("FF_MAP_IMAGE")
	if not env_map.is_empty():
		_on_map_file(env_map)


func _fill_map_projection_pick() -> void:
	map_proj_pick.clear()
	for pair in [[MapProjection.MERCATOR, "墨卡托 mercator"],
			[MapProjection.EQUIRECTANGULAR, "等距圆柱 equirectangular"]]:
		map_proj_pick.add_item(UiText.t(pair[1]), 0)
		map_proj_pick.set_item_metadata(map_proj_pick.item_count - 1, pair[0])
	for i in map_proj_pick.item_count:
		if str(map_proj_pick.get_item_metadata(i)) == str(_map_cfg().get("projection", MapProjection.MERCATOR)):
			map_proj_pick.select(i)
			break


func _refresh_map_worlds() -> void:
	var was := _map_syncing
	_map_syncing = true
	map_world_pick.clear()
	for id in world_ids:
		var disp := _zh_name("worlds", id)
		map_world_pick.add_item(UiText.f(FMT_ID_NAME, [id, disp]) if not disp.is_empty() else id, 0)
		map_world_pick.set_item_metadata(map_world_pick.item_count - 1, id)
	if world_ids.is_empty():
		map_world_pick.add_item(UiText.t("（Worlds/ 下没有世界文件）"), 0)
		map_world_pick.set_item_disabled(0, true)
	for i in map_world_pick.item_count:
		if str(map_world_pick.get_item_metadata(i)) == current_world_id:
			map_world_pick.select(i)
	_map_syncing = was


func _on_map_world_picked(index: int) -> void:
	var id := str(map_world_pick.get_item_metadata(index))
	_reset_map_view()
	_select_world(id)


## 把世界文档里的地图配置回填到控件（回填期间屏蔽回写），并按需重新加载参考图。
## refresh_cities = false 用于拖动线/滚轮过程中的高频刷新（城市列表没变）。
func _sync_map_controls(refresh_cities: bool = true) -> void:
	var was := _map_syncing
	_map_syncing = true
	var cfg := _map_cfg()
	var has_world := current_world_id != ""
	for i in map_world_pick.item_count:
		if str(map_world_pick.get_item_metadata(i)) == current_world_id:
			map_world_pick.select(i)
	for i in map_proj_pick.item_count:
		if str(map_proj_pick.get_item_metadata(i)) == str(cfg["projection"]):
			map_proj_pick.select(i)
	map_lat_top_spin.value = float(cfg["lat_top"])
	map_lat_bottom_spin.value = float(cfg["lat_bottom"])
	map_center_spin.value = float(cfg["center_long"])
	map_span_spin.value = float(cfg["lon_span"])
	map_proj_pick.disabled = not has_world
	map_lat_top_spin.editable = has_world
	map_lat_bottom_spin.editable = has_world
	map_center_spin.editable = has_world
	map_span_spin.editable = has_world
	map_load_btn.disabled = not has_world
	map_reset_btn.disabled = map_texture == null
	if str(cfg["image"]) != _map_tex_path:
		_load_map_texture(str(cfg["image"]))
		map_reset_btn.disabled = map_texture == null
	map_aspect_btn.disabled = not (map_texture != null and has_world)
	if map_texture == null and _map_pick != "":
		_set_map_pick("")
	map_pick_zero_btn.disabled = map_texture == null
	map_equator_btn.disabled = map_texture == null
	_map_syncing = was
	if refresh_cities:
		_refresh_map_cities()
	_refresh_map_layers()
	_update_map_readout()
	map_view.queue_redraw()


func _load_map_texture(path: String) -> void:
	_map_tex_path = path
	map_texture = null
	if path.is_empty():
		return
	# res:// 数据路径按数据根解析（导出版里 "res://Maps/x" 就是 data/Maps/x），再转 OS 路径
	var abs_path := SettingsStore.os_path(SettingsStore.resolve_media_path(path))
	var img := Image.load_from_file(abs_path)
	if img == null or img.is_empty():
		_set_status(UiText.f("参考图加载失败：%s", [path]))
		return
	map_texture = ImageTexture.create_from_image(img)


## 当前世界下的城市（地图页下拉框 + 画布标记）。
func _refresh_map_cities() -> void:
	map_city_pick.clear()
	_map_cities.clear()
	for id in city_ids:
		var cd := SettingsStore.load_city(id)
		if current_world_id != "" and str(cd.get("world", "")) == current_world_id:
			_map_cities[id] = cd
	for id in _map_cities:
		var disp := _zh_name("cities", str(id))
		map_city_pick.add_item(UiText.f(FMT_ID_NAME, [id, disp]) if not disp.is_empty() else str(id), 0)
		map_city_pick.set_item_metadata(map_city_pick.item_count - 1, str(id))
	if _map_cities.is_empty():
		map_city_pick.add_item(UiText.t("（该世界下暂无城市——先到「城市」页指定所属世界）"), 0)
		map_city_pick.set_item_disabled(0, true)
	if not _map_cities.has(map_city_id):
		map_city_id = str(_map_cities.keys()[0]) if not _map_cities.is_empty() else ""
	_select_map_city_pick()
	map_view.queue_redraw()


func _select_map_city_pick() -> void:
	for i in map_city_pick.item_count:
		if str(map_city_pick.get_item_metadata(i)) == map_city_id:
			map_city_pick.select(i)
			break
	map_view.queue_redraw()


func _on_map_city_picked(index: int) -> void:
	map_city_id = str(map_city_pick.get_item_metadata(index))
	map_view.queue_redraw()


func _on_map_load() -> void:
	_map_dialog.popup_centered(Vector2i(820, 560))


## 「导入时复制到工程」：偏好持久化（随改随存）。
func _on_map_import_toggled(pressed: bool) -> void:
	_map_import_copy = pressed
	var p := SettingsStore.load_preferences()
	p["map_import_copy"] = pressed
	SettingsStore.save_preferences(p)


func _on_map_file(path: String) -> void:
	if current_world_id.is_empty():
		_set_status(UiText.t("请先选择世界——参考图挂在世界上"))
		return
	var img := Image.load_from_file(path)
	if img == null or img.is_empty():
		_set_status(UiText.f("参考图加载失败：%s", [path]))
		return
	# 导入设置（收官批复）：复制一份进工程 Maps/<世界ID>/，存相对路径——世界文件夹整体拷走即可分享
	var stored := path
	if _map_import_copy:
		var dir := SettingsStore.os_path(SettingsStore.maps_dir()).path_join(current_world_id)
		DirAccess.make_dir_recursive_absolute(dir)
		var dst := dir.path_join(path.get_file())
		if SettingsStore.os_path(path) == dst:
			stored = path  # 选的本来就是数据根里的这份
		elif DirAccess.copy_absolute(path, dst) == OK:
			stored = "res://Maps/%s/%s" % [current_world_id, path.get_file()]
		else:
			_set_status(UiText.t("参考图复制到工程失败，改用原路径"))
	_map_cfg()["image"] = stored
	_reset_map_view()
	_sync_map_controls()
	_set_status(UiText.f("参考图已加载（%d×%d）——点击或拖动给选中城市定点；图片路径与经纬范围用「保存当前页」落盘", [
		img.get_width(), img.get_height()]))


func _on_map_proj_picked(index: int) -> void:
	if _map_syncing or current_world_id.is_empty():
		return
	_map_cfg()["projection"] = str(map_proj_pick.get_item_metadata(index))
	_sync_map_controls()


func _on_map_lat_top_changed(v: float) -> void:
	if _map_syncing or current_world_id.is_empty():
		return
	_map_cfg()["lat_top"] = _round2(v)
	if float(_map_cfg()["lat_bottom"]) >= v:
		map_lat_bottom_spin.value = v - MapProjection.MIN_WINDOW
	_update_geo_inputs()
	map_view.queue_redraw()


func _on_map_lat_bottom_changed(v: float) -> void:
	if _map_syncing or current_world_id.is_empty():
		return
	_map_cfg()["lat_bottom"] = _round2(v)
	if float(_map_cfg()["lat_top"]) <= v:
		map_lat_top_spin.value = v + MapProjection.MIN_WINDOW
	_update_geo_inputs()
	map_view.queue_redraw()


func _on_map_center_changed(v: float) -> void:
	if _map_syncing or current_world_id.is_empty():
		return
	_map_cfg()["center_long"] = _round2(v)
	map_view.queue_redraw()


func _on_map_span_changed(v: float) -> void:
	if _map_syncing or current_world_id.is_empty():
		return
	_map_cfg()["lon_span"] = _round2(v)
	map_view.queue_redraw()


## 真墨卡托图纵横比例尺一致：按图片宽高比与覆盖经度反推上下缘纬度（赤道位置保持不动）。
func _on_map_aspect_pressed() -> void:
	if map_texture == null:
		return
	var w := MapProjection.lat_window_from_aspect(map_texture.get_width(), map_texture.get_height(), _map_cfg())
	map_lat_top_spin.value = _round2(float(w["lat_top"]))
	map_lat_bottom_spin.value = _round2(float(w["lat_bottom"]))
	_set_status(UiText.f("按图片比例推算：上缘 %.2f°、下缘 %.2f°（记得保存）", [w["lat_top"], w["lat_bottom"]]))


func _on_map_pick_zero_toggled(pressed: bool) -> void:
	_set_map_pick("prime" if pressed else "")


func _on_map_pick_equator_toggled(pressed: bool) -> void:
	_set_map_pick("equator" if pressed else "")


## 点选模式（0° 经线 / 赤道二选一）：此状态下点击不给城市定点。
func _set_map_pick(pick: String) -> void:
	_map_pick = pick if map_texture != null else ""
	map_pick_zero_btn.set_pressed_no_signal(_map_pick == "prime")
	map_equator_btn.set_pressed_no_signal(_map_pick == "equator")
	_update_map_readout()


func _apply_equator_window(v: float, base: Dictionary) -> void:
	var w := MapProjection.lat_window_for_equator_at(clampf(v, -1.0, 2.0), base)
	var cfg := _map_cfg()
	cfg["lat_top"] = _round2(float(w["lat_top"]))
	cfg["lat_bottom"] = _round2(float(w["lat_bottom"]))
	_sync_map_controls(false)


func _update_map_readout() -> void:
	if _map_pick == "prime":
		map_readout.text = UiText.t("点选 0° 经线：在参考图上点击 0° 经线所在的一列（此状态下点击不会给城市定点）")
	elif _map_pick == "equator":
		map_readout.text = UiText.t("点选赤道：在参考图上点击赤道所在的一行（此状态下点击不会给城市定点）")
	elif _map_drag == "city":
		var ll := MapProjection.from_uv(_map_drag_uv, _map_cfg())
		map_readout.text = UiText.f("拖动中：经度 %.2f°   纬度 %.2f°", [ll.y, ll.x])
	elif _map_hover_in:
		map_readout.text = UiText.f("鼠标处：经度 %.2f°   纬度 %.2f°", [_map_hover_ll.y, _map_hover_ll.x])
	elif _map_tex_path != "" and map_texture != null:
		map_readout.text = UiText.t("点击给选中城市定点（即存，城市锚定在图上这个位置）；拖动橙色的 0° 经线 / 赤道线调整；拖动空白处平移、滚轮缩放、双击复位。投影与经纬范围的改动用「保存当前页」落盘")
	else:
		map_readout.text = UiText.t("参考图挂在当前世界上。加载后可给城市定点、标定 0° 经线与赤道")


func _reset_map_view() -> void:
	_map_pan = Vector2.ZERO
	_map_zoom = 1.0
	map_view.queue_redraw()


# —— 画布几何 ——

## 参考图在 MapView 里的适配矩形（保持纵横比，留 8px 边距；即 pan=0、zoom=1 时的显示）。
func _map_fit_rect() -> Rect2:
	if map_texture == null or map_view.size.x <= 0 or map_view.size.y <= 0:
		return Rect2()
	var ts := Vector2(map_texture.get_width(), map_texture.get_height())
	var avail := map_view.size - Vector2(16, 16)
	var scale := minf(avail.x / ts.x, avail.y / ts.y)
	var size := ts * scale
	return Rect2((map_view.size - size) * 0.5, size)


## 参考图当前在 MapView 里的显示矩形（含平移与缩放）。图片归一化坐标 (u, v) 落在 rect.position + (u, v)·rect.size。
func _map_rect() -> Rect2:
	var fit := _map_fit_rect()
	if fit.size == Vector2.ZERO:
		return Rect2()
	var size := fit.size * _map_zoom
	var center_ref := Vector2(0.5, 0.5) + _map_pan  # 图片上位于视图中心的点
	return Rect2(map_view.size * 0.5 - center_ref * size, size)


## MapView 像素 → 图片归一化坐标（u 可越出 0..1：那是没有参考图的经度）。
func _px_to_uv(px: Vector2, rect: Rect2) -> Vector2:
	return (px - rect.position) / rect.size


## 越出图片的归一化坐标 → MapView 像素（按经度环绕，取离视图中心最近的那一份）。
func _uv_to_px(uv: Vector2, rect: Rect2) -> Vector2:
	var x0 := rect.position.x + uv.x * rect.size.x
	var w := rect.size.x * _map_period()
	if w > 0.5:
		var k := roundf((map_view.size.x * 0.5 - x0) / w)
		x0 += k * w
	return Vector2(x0, rect.position.y + uv.y * rect.size.y)


func _set_pan(p: Vector2) -> void:
	_map_pan = p
	_map_pan.y = clampf(_map_pan.y, -0.5, 0.5)  # 视图中心不跑出参考图的上下缘
	var period := _map_period()
	if is_equal_approx(period, 1.0):
		_map_pan.x = wrapf(_map_pan.x, -0.5, 0.5)  # 整圈图：环绕
	map_view.queue_redraw()


## 经度环绕：视图里能看到图片的第几份拷贝（k = 0 是原图）。
func _visible_tiles(rect: Rect2, view: Rect2) -> Array:
	var w := rect.size.x * _map_period()
	if w <= 0.5:
		return [0]  # 覆盖经度太小：环绕的重复图不到半像素，只画一份
	var out := []
	var kmin := floori((view.position.x - rect.end.x) / w) - 1
	var kmax := mini(ceili((view.end.x - rect.position.x) / w) + 1, kmin + 72)
	for k in range(kmin, kmax + 1):
		out.append(k)
	return out


func _city_data(id: String) -> Dictionary:
	if id == current_city_id and not current_city.is_empty():
		return current_city  # 城市页的当前文档：以内存草稿为准
	return _map_cities.get(id, {})


## 城市在图片归一化坐标里的位置：锚定图上位置的直接取；经纬度锁定的按经纬度映射（纬度越出图外钉在边缘）。
func _city_uv(id: String) -> Vector2:
	var cd := _city_data(id)
	if cd.is_empty():
		return Vector2(-999.0, -999.0)
	if str(cd.get("anchor", ANCHOR_LATLONG)) == ANCHOR_MAP:
		return _map_xy(cd)
	var uv := MapProjection.to_uv(float(cd.get("lati", 0.0)), float(cd.get("long", 0.0)), _map_cfg())
	return Vector2(uv.x, clampf(uv.y, 0.0, 1.0))


func _draw_map_view() -> void:
	var view := Rect2(Vector2.ZERO, map_view.size)
	map_view.draw_rect(view, MAP_BLANK_OUT)
	var rect := _map_rect()
	var font := get_theme_default_font()
	if rect.size == Vector2.ZERO:
		map_view.draw_string(font, Vector2(12, 24), UiText.t("先选择世界并点「加载参考图…」（图片挂在世界上）"),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color(0.7, 0.76, 0.86))
		return
	var cfg := _map_cfg()
	var period := _map_period()
	var tiles := _visible_tiles(rect, view)
	var band := view.intersection(Rect2(0.0, rect.position.y, view.size.x, rect.size.y))
	if band.size.x > 0.0 and band.size.y > 0.0:
		map_view.draw_rect(band, MAP_BLANK_IN)  # 图带里没有参考图的经度 = 空位
	# 先画图、再叠网格——网格压在参考图之上才看得见
	for k in tiles:
		var r := Rect2(rect.position + Vector2(float(k) * period * rect.size.x, 0.0), rect.size)
		if not r.intersects(view):
			continue
		map_view.draw_texture_rect(map_texture, r, false)
		map_view.draw_rect(r, Color(1, 1, 1, 0.45), false, 1.0)
	for lon in range(-180, 180, 30):
		var u := MapProjection.to_uv(0.0, float(lon), cfg).x
		var prime := lon == 0
		for k in tiles:
			var x := rect.position.x + (u + float(k) * period) * rect.size.x
			if x < view.position.x - 1.0 or x > view.end.x + 1.0:
				continue
			map_view.draw_line(Vector2(x, rect.position.y), Vector2(x, rect.end.y),
					MAP_HANDLE if prime else MAP_GRID, 2.5 if prime else 1.0)
			_draw_map_label(font, Vector2(x + 4, clampf(rect.position.y, 0.0, view.end.y - 20.0) + 18.0),
					_lon_label(lon), MAP_HANDLE if prime else Color(1, 1, 1, 0.92))
	for lat in [-60, -30, 0, 30, 60]:
		var v := MapProjection.to_uv(float(lat), 0.0, cfg).y
		var y := rect.position.y + v * rect.size.y
		if y < view.position.y - 4.0 or y > view.end.y + 4.0:
			continue
		var equator: bool = lat == 0
		map_view.draw_line(Vector2(0.0, y), Vector2(view.size.x, y), MAP_HANDLE if equator else MAP_GRID, 2.5 if equator else 1.0)
		_draw_map_label(font, Vector2(6.0, y - 5.0), _lat_label(lat), MAP_HANDLE if equator else Color(1, 1, 1, 0.92))
	# 图层（批L/批M）：现象路线网 / 因子几何——压在网格上、城市标记之下
	if _map_layer_phen and _ed_map_phen_ok():
		_draw_phen_layer(rect, cfg, font)
	if _map_layer_fac and _ed_map_phen_ok():
		_draw_fac_layer(rect, cfg, font)
	if _map_layer_svg and _ed_map_fac_ok():
		_draw_svg_assets_layer(rect, cfg, font)
	# 城市标记（只画当前世界下的城市，即下拉框里那些）
	for id in _map_cities:
		var uv := _map_drag_uv if (_map_drag == "city" and str(id) == _map_drag_city) else _city_uv(str(id))
		if uv.x < -900.0:
			continue
		var pos := _uv_to_px(uv, rect)
		if not view.grow(40.0).has_point(pos):
			continue
		var locked := str(_city_data(str(id)).get("anchor", ANCHOR_LATLONG)) == ANCHOR_LATLONG
		var is_current := str(id) == map_city_id
		var col: Color = MAP_HANDLE if is_current else (MAP_LOCKED if locked else MAP_CITY)
		var r := 6.0 if is_current else 4.5
		map_view.draw_circle(pos, r, col)
		map_view.draw_arc(pos, r + 1.5, 0, TAU, 24, Color(0, 0, 0, 0.7), 1.5)
		if locked:  # 经纬度锁定的城市：外加一个方框
			map_view.draw_rect(Rect2(pos - Vector2(r + 3.5, r + 3.5), Vector2(2.0 * r + 7.0, 2.0 * r + 7.0)), col, false, 1.0)
		if is_current:
			map_view.draw_arc(pos, 11.0, 0, TAU, 24, Color(MAP_HANDLE, 0.95), 2.0)
		var name := _zh_name("cities", str(id))
		_draw_map_label(font, pos + Vector2(11, -7), name if not name.is_empty() else str(id), col)
	_draw_geo_overlays()  # 批U：选中锚的控制柄 + 钢笔预览（画在图层之上）


func _draw_map_label(font: Font, pos: Vector2, text: String, col: Color) -> void:
	map_view.draw_string_outline(font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, 3, Color(0, 0, 0, 0.85))
	map_view.draw_string(font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, col)


func _lon_label(lon: int) -> String:
	if lon == 0:
		return "0°"
	if lon > 0:
		return "%d°E" % lon
	if lon == -180:
		return "180°"
	return "%d°W" % -lon


func _lat_label(lat: int) -> String:
	if lat == 0:
		return UiText.t("0° 赤道")
	return "%d°N" % lat if lat > 0 else "%d°S" % -lat


# —— 画布交互：平移 / 缩放 / 拖线 / 拖城市 / 点击定点 / 点选 ——

func _on_map_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		_map_motion((event as InputEventMouseMotion).position)
		return
	var mb := event as InputEventMouseButton
	if mb == null:
		return
	if mb.button_index == MOUSE_BUTTON_WHEEL_UP or mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
		if mb.pressed:
			_map_zoom_at(mb.position, 1.25 if mb.button_index == MOUSE_BUTTON_WHEEL_UP else 0.8)
		return
	if mb.button_index != MOUSE_BUTTON_LEFT:
		return
	if mb.pressed:
		_map_press(mb)
	else:
		_map_release(mb)


func _map_motion(pos: Vector2) -> void:
	var rect := _map_rect()
	if rect.size == Vector2.ZERO:
		return
	match _map_drag:
		"pan":
			_map_drag_moved = maxf(_map_drag_moved, (pos - _map_drag_grab).length())
			_set_pan(_map_drag_start - (pos - _map_drag_grab) / _map_drag_base)
		"prime":
			# 0° 经线跟随鼠标：鼠标处原来的经度保持不变
			var lon_now := MapProjection.from_uv(Vector2(_px_to_uv(pos, rect).x, 0.5), _map_cfg()).y
			_map_drag_center = MapProjection.wrap_long(_map_drag_center + MapProjection.wrap_long(_map_drag_lon - lon_now))
			_map_drag_lon = lon_now
			_map_cfg()["center_long"] = _map_drag_center
			_sync_map_controls(false)
		"equator":
			_apply_equator_window((pos.y - rect.position.y) / rect.size.y, _map_drag_window)
		"city":
			_map_drag_uv = _px_to_uv(pos, rect) + _map_drag_offset
			map_view.queue_redraw()
		"pen":
			# 钢笔拖动：预览柄延伸（锚钉在按下处不动）
			_map_drag_moved = maxf(_map_drag_moved, (pos - _map_drag_grab).length())
			_map_drag_pt = _geo_uv_to_val(_px_to_uv(pos, rect), _geo_target())
			map_view.queue_redraw()
		"ghandle":
			_map_drag_pt = _geo_uv_to_val(_px_to_uv(pos, rect), _geo_target())
			map_view.queue_redraw()
		"gseg":
			# 批X PS 手感：拖线段=该段两端锚随动（实时写回）
			var tgx := _geo_target()
			if not tgx.is_empty():
				var dvx: Vector2 = _geo_uv_to_val(_px_to_uv(pos, rect), tgx) - _map_shape_grab_mouse_val
				var anchx: Array = (_map_shape_start_anchors as Array).duplicate(true)
				var six := int(str(_map_drag_node).get_slice(":", 1))
				if six >= 0 and six + 1 < anchx.size():
					anchx[six]["pos"] = (anchx[six]["pos"] as Vector2) + dvx
					anchx[six + 1]["pos"] = (anchx[six + 1]["pos"] as Vector2) + dvx
					_geo_set_d(tgx, _d_from_anchors(anchx, _geo_closed(tgx), _geo_fmt(tgx)))
					map_view.queue_redraw()
		"geo_shape":
			# 批W：整体移动——以鼠标值的位移平移全部锚（实时写回）
			var tgw := _geo_target()
			if not tgw.is_empty():
				var dv: Vector2 = _geo_uv_to_val(_px_to_uv(pos, rect), tgw) - _map_shape_grab_mouse_val
				var anchs: Array = (_map_shape_start_anchors as Array).duplicate(true)
				for anc in anchs:
					anc["pos"] = (anc["pos"] as Vector2) + dv
				_geo_set_d(tgw, _d_from_anchors(anchs, _geo_closed(tgw), _geo_fmt(tgw)))
				map_view.queue_redraw()
		"snode":
			# 批V 勘误：match 原缺此分支——SVG 锚拖动从未生效（「端点不能移动」实锤）
			var uvs := _px_to_uv(pos, rect) + _map_drag_uv_off
			var sa := _map_sel_asset()
			var spa := "route"
			if not sa.is_empty():
				spa = _asset_space(sa)
			_svg_drag_pt = _svg_uv_to_val(uvs, spa, _svg_drag_anchor)
			map_view.queue_redraw()
		"pnode", "fnode":
			# 批W 勘误：前缀判断原为 "p:"/"s:"——与 "pnode:"/"fnode:" 永不匹配，
			# 路线锚一直走因子换算（坐标乱飞 = 「端点不能拖动」的第二实锤）
			var uv := _px_to_uv(pos, rect) + _map_drag_uv_off
			if _map_drag_node.begins_with("pnode:"):
				var cfgm := _map_cfg()
				var lln := MapProjection.from_uv(uv, cfgm)
				var lat_top := float(cfgm.get("lat_top", 90.0))
				var lat_bot := float(cfgm.get("lat_bottom", -90.0))
				_map_drag_pt = Vector2(clampf(uv.x, 0.0, 1.0),
						clampf((lat_top - lln.x) / maxf(0.0001, lat_top - lat_bot), 0.0, 1.0))
			else:
				var lln2 := MapProjection.from_uv(uv, _map_cfg())
				_map_drag_pt = Vector2(lln2.y, lln2.x)  # 因子存 (经度, 纬度)
			map_view.queue_redraw()
		_:
			var uv := _px_to_uv(pos, rect)
			_map_hover_in = uv.y >= 0.0 and uv.y <= 1.0
			_map_hover_ll = MapProjection.from_uv(uv, _map_cfg())
			_map_mouse_px = pos  # 钢笔预览/闭合圈用
			if _map_tool == "pen":
				map_view.queue_redraw()
			map_view.mouse_default_cursor_shape = Control.CURSOR_DRAG if _map_hit(pos, rect) != "" else Control.CURSOR_ARROW
	_update_map_readout()


func _map_press(mb: InputEventMouseButton) -> void:
	var rect := _map_rect()
	var cfg := _map_cfg()
	if mb.double_click:
		if _map_tool == "pen":
			_pen_close(_geo_target())  # 批V：双击=闭合（因子层等封闭图形的常用收尾；<3 锚会有提示）
			return
		# D2：双击锚 = 平滑↔转角；空白处双击仍复位视图
		var hd := _map_hit(mb.position, rect)
		var kk := -1
		if hd.begins_with("snode:") or hd.begins_with("fnode:"):
			kk = int(hd.get_slice(":", 1))
		elif hd.begins_with("pnode:"):
			kk = int(hd.get_slice(":", 2))
		if kk >= 0:
			_geo_sel = kk
			_geo_toggle_smooth(_geo_target(), kk)
			return
		_reset_map_view()
		return
	if _map_tool == "pen":
		# 钢笔（PS 口径）：锚钉在按下处，拖出的是两侧对称柄；悬停起点圆圈=单击闭合
		var tp := _geo_target()
		if tp.is_empty():
			_set_status(UiText.t("钢笔需要先选中几何：勾选层并选择路线/因子/资产"))
			_map_drag = "pan"
			_map_drag_grab = mb.position
			_map_drag_start = _map_pan
			_map_drag_base = rect.size
			_map_drag_moved = 0.0
			return
		var parsedp: Dictionary = _parse_anchors(_geo_d(tp))
		var anchp: Array = parsedp["anchors"]
		if _geo_space(tp) != "route" and anchp.size() >= 3 and not bool(parsedp["closed"]) \
				and _geo_val_to_px(anchp[0]["pos"], tp, rect).distance_to(mb.position) <= 11.0:
			_pen_close(tp)
			return
		# 批V：钢笔下按中已有锚/柄 = 拖动移动（端点必须能移动）；工具保持钢笔
		_map_tool = "select"
		var hita := _map_hit(mb.position, rect)
		_map_tool = "pen"
		if hita != "":
			_map_tool = "select"
			_map_press(mb)  # 复用选择分支起拖（motion/落定写回均按既有锚语义）
			_map_tool = "pen"
			return
		_map_drag = "pen"
		_map_drag_grab = mb.position
		_map_drag_start = _geo_uv_to_val(_px_to_uv(mb.position, rect), tp)  # 按下值=锚位置
		_map_drag_pt = _map_drag_start
		_map_drag_moved = 0.0
		return
	if _map_pick != "":
		var uv := _px_to_uv(mb.position, rect)
		if _map_pick == "prime":
			# 把点中的一列认作 0° 经线 → 换算出图片中点的经度
			var center := _round2(MapProjection.center_long_for_zero_at(uv.x, cfg))
			cfg["center_long"] = center
			if map_texture != null:
				cfg["prime_px"] = _px_to_uv(uv, rect).x * float(map_texture.get_width())
				cfg["pixel_anchored"] = true  # 像素线锚定（批T-2/批V）：px 为准，度数同步派生
			_set_map_pick("")
			_sync_map_controls()
			_set_status(UiText.f("已把该位置设为 0° 经线：中央经线 = %.2f°（记得保存）", [center]))
		else:
			if uv.y < 0.0 or uv.y > 1.0:
				_set_status(UiText.t("请点在参考图的上下缘之间"))
				return
			_apply_equator_window(uv.y, cfg)
			if map_texture != null:
				cfg["equator_px"] = uv.y * float(map_texture.get_height())
				cfg["pixel_anchored"] = true  # 像素线锚定（批T-2/批V）
			_set_map_pick("")
			_sync_map_controls()
			_set_status(UiText.f("已把该行设为赤道：上缘 %.2f°、下缘 %.2f°（记得保存）", [cfg["lat_top"], cfg["lat_bottom"]]))
		return
	var hit := _map_hit(mb.position, rect)
	# 批W：Ctrl+按锚 = 整体移动图形（因子层批复；三空间通用）
	if (hit.begins_with("snode:") or hit.begins_with("pnode:") or hit.begins_with("fnode:")
			or hit.begins_with("gseg:")) and Input.is_key_pressed(KEY_CTRL):
		# 批Y：Ctrl+端点（首/末锚）= 续画；Ctrl+中段锚/线段 = 整体移动
		if not hit.begins_with("gseg:"):
			var tt := _geo_target()
			var ac: Array = _parse_anchors(_geo_d(tt))["anchors"]
			var ki := -1
			if hit.begins_with("pnode:"):
				ki = int(hit.get_slice(":", 2))
			else:
				ki = int(hit.get_slice(":", 1))
			if ki == 0 or ki == ac.size() - 1:
				_geo_resume_pen(tt, ki)
				map_view.mouse_default_cursor_shape = Control.CURSOR_DRAG
				return
		_begin_geo_shape_drag(hit, mb, rect)
		map_view.mouse_default_cursor_shape = Control.CURSOR_DRAG
		map_view.queue_redraw()
		return
	if hit.begins_with("ghandle:"):
		_map_drag = "ghandle"  # 选中锚的控制柄：拖动调整（无 Alt=对称，Alt=断开）
		_map_drag_node = hit
		var tgt := _geo_target()
		var anch0: Array = _parse_anchors(_geo_d(tgt))["anchors"]
		var a0: Dictionary = anch0[_geo_sel]
		var side0 := hit.get_slice(":", 1)
		_map_drag_pt = (a0["pos"] as Vector2) + (a0.get("h_" + side0, Vector2.ZERO) as Vector2)
	elif hit.begins_with("gseg:"):
		_map_drag = "gseg"
		_map_drag_node = hit
		var tgs := _geo_target()
		_map_shape_start_anchors = (_parse_anchors(_geo_d(tgs))["anchors"] as Array).duplicate(true)
		_map_shape_grab_mouse_val = _geo_uv_to_val(_px_to_uv(mb.position, rect), tgs)
		_geo_sel = -1
	elif hit.begins_with("city:"):
		# 批W：城市定位勾选框打开时才到这里——选中并拖动一步到位
		_map_drag = "city"
		_map_drag_city = hit.substr(5)
		map_city_id = _map_drag_city
		_select_map_city_pick()
		_map_drag_uv = _city_uv(_map_drag_city)
		_map_drag_offset = _map_drag_uv - _px_to_uv(mb.position, rect)
	elif hit.begins_with("pnode:"):
		_map_drag = "pnode"
		_map_drag_node = hit
		var pp := hit.substr(6).split(":")
		_geo_sel = int(pp[1])  # 选中锚：控制柄画在这（批U）
		_geo_float_refresh()
		var routes0 := _map_sel_routes()
		if int(pp[0]) < 0 or int(pp[0]) >= routes0.size():
			return
		var geo0: Dictionary = _route_geo_target(routes0[int(pp[0])])
		var verts: PackedVector2Array = WeatherEngine._parse_route_verts(
				str(geo0.get("d", "")))["verts"]
		if int(pp[1]) < 0 or int(pp[1]) >= verts.size():
			return
		_map_drag_pt = verts[int(pp[1])]
		_map_drag_uv_off = _route_uv(_map_drag_pt, _map_cfg()) - _px_to_uv(mb.position, rect)
	elif hit.begins_with("snode:"):
		_map_drag = "snode"
		_map_drag_node = hit
		_geo_sel = int(hit.substr(6))  # 选中锚：控制柄画在这（批U）
		_geo_float_refresh()
		var rect0 := _map_rect()
		_svg_drag_anchor = MapProjection.from_uv(_px_to_uv(map_view.size * 0.5, rect0), _map_cfg())
		var a0 := _map_sel_asset()
		var vs0: PackedVector2Array = WeatherEngine._parse_route_verts(str(a0.get("d", "")))["verts"]
		_svg_drag_pt = vs0[int(hit.substr(6))]
		_map_drag_uv_off = _svg_node_uv(_svg_drag_pt, _asset_space(a0), _svg_drag_anchor, _map_cfg(), rect0) \
				- _px_to_uv(mb.position, rect0)
	elif hit.begins_with("fnode:"):
		_map_drag = "fnode"
		_map_drag_node = hit
		_geo_sel = int(hit.substr(6))  # 选中锚：控制柄画在这（批U）
		var f0 := _map_sel_factor()
		var sh0: Dictionary = _factor_shape_entry(f0)
		var verts0: PackedVector2Array = WeatherEngine._parse_route_verts(str(sh0.get("path", "")))["verts"]
		_map_drag_pt = verts0[int(hit.substr(6))]
		_map_drag_uv_off = MapProjection.to_uv(_map_drag_pt.y, _map_drag_pt.x, _map_cfg()) \
				- _px_to_uv(mb.position, rect)
	elif hit == "prime":
		_map_drag = "prime"
		_map_drag_center = float(cfg["center_long"])
		_map_drag_lon = MapProjection.from_uv(Vector2(_px_to_uv(mb.position, rect).x, 0.5), cfg).y
	elif hit == "equator":
		_map_drag = "equator"
		_map_drag_window = {"lat_top": float(cfg["lat_top"]), "lat_bottom": float(cfg["lat_bottom"]),
			"projection": str(cfg["projection"])}
	else:
		_map_drag = "pan"  # 松开时几乎没动 = 点击定点
		_map_drag_grab = mb.position
		_map_drag_start = _map_pan
		_map_drag_base = rect.size
		_map_drag_moved = 0.0
	map_view.mouse_default_cursor_shape = Control.CURSOR_DRAG
	map_view.queue_redraw()


func _map_release(mb: InputEventMouseButton) -> void:
	var was := _map_drag
	var node := _map_drag_node
	_map_drag = ""
	_map_drag_node = ""
	if was == "pan":
		if _map_drag_moved < 4.0:
			var uv := _px_to_uv(mb.position, _map_rect())
			# 批X 实锤（覆盖洛沅定位的元凶）：点击定点锁进「城市定位」勾选——
			# 不勾选时点击地图绝不写城市定位
			if _map_tool == "select" and _map_city_edit:
				_click_place(uv)
	elif was == "pen":
		var tr := _geo_target()
		if not tr.is_empty():
			var delta: Vector2 = (_map_drag_pt as Vector2) - (_map_drag_start as Vector2)
			_pen_place(tr, _map_drag_start, delta if _map_drag_moved >= 4.0 else Vector2.ZERO)
			_set_status(UiText.t("已落锚（继续单击/拖动；点起点圆圈闭合；「结束绘制」回选择）"))
	elif was == "ghandle":
		_geo_handle_writeback(node.get_slice(":", 1))
	elif was == "geo_shape":
		_refresh_map_layers()
		_set_status(UiText.t("已整体移动图形（Ctrl 拖动；「保存层编辑」落盘）"))
	elif was == "gseg":
		_refresh_map_layers()
		_set_status(UiText.t("线段已移动（两端锚随动；「保存层编辑」落盘）"))
	elif was == "pnode" or was == "fnode" or was == "snode":
		_map_node_writeback(node)  # 批W 勘误（第三实锤）：必须传完整命中串——写回要从中解析锚下标；
		# 原传 was（仅类型）→ substr 得空 → 静默无效（「端点不能拖动」的最终根因）
	elif was == "prime":
		_map_cfg()["center_long"] = _round2(_map_drag_center)  # 拖动过程不取整，落定才取
		_sync_map_controls(false)
	elif was == "city":
		_place_city_at(_map_drag_city, _map_drag_uv)
	map_view.mouse_default_cursor_shape = Control.CURSOR_ARROW
	map_view.queue_redraw()
	_update_map_readout()


## 鼠标按在什么可拖的东西上："city:<ID>" | "prime" | "equator" | ""。
# —— 地图图层（批L/批M）：现象路线网 + 因子几何 ——两套绘制系统共用地图窗换算。

const MAP_ROUTE_COLS := [Color(0.4, 0.85, 0.95), Color(0.95, 0.6, 0.4),
		Color(0.6, 0.9, 0.5), Color(0.85, 0.55, 0.9)]


## 图层编辑的数据来自「现象页」当前世界，且必须与地图页当前世界一致（坐标窗才有意义）。
func _ed_map_phen_ok() -> bool:
	return not phen_world_id.is_empty() and phen_world_id == current_world_id


## 因子/SVG 资产是世界所属（批Q）：只要地图页有当前世界即可。
func _ed_map_fac_ok() -> bool:
	return not current_world_id.is_empty()


func _map_phen_entry() -> Dictionary:
	var arr := _phen_list()
	if _map_mphen >= 0 and _map_mphen < arr.size():
		var e: Variant = arr[_map_mphen]
		return e if typeof(e) == TYPE_DICTIONARY else {}
	return {}


func _map_sel_routes() -> Array:
	var e := _map_phen_entry()
	var rv: Variant = e.get("routes")
	return rv if typeof(rv) == TYPE_ARRAY else []


func _map_sel_route_dict() -> Dictionary:
	var routes := _map_sel_routes()
	if _map_mroute >= 0 and _map_mroute < routes.size():
		var r: Variant = routes[_map_mroute]
		return r if typeof(r) == TYPE_DICTIONARY else {}
	return {}


func _map_sel_factor() -> Dictionary:
	var arr := _gf_list()
	if _map_mfac >= 0 and _map_mfac < arr.size():
		var f: Variant = arr[_map_mfac]
		return f if typeof(f) == TYPE_DICTIONARY else {}
	return {}


## 路线归一化坐标 → (纬度, 经度)——线性地图窗（引擎 _norm_to_ll 同式）。
func _route_norm_to_ll(p: Vector2, cfg: Dictionary) -> Vector2:
	var lat_top := float(cfg.get("lat_top", 90.0))
	var lat_bot := float(cfg.get("lat_bottom", -90.0))
	var span := float(cfg.get("lon_span", 360.0))
	var c := float(cfg.get("center_long", 0.0))
	return Vector2(lat_top - p.y * (lat_top - lat_bot), p.x * span + c - span * 0.5)


func _route_uv(p: Vector2, cfg: Dictionary) -> Vector2:
	var ll := _route_norm_to_ll(p, cfg)
	return MapProjection.to_uv(ll.x, ll.y, cfg)


func _ll_px(lat: float, long: float, rect: Rect2, cfg: Dictionary) -> Vector2:
	return _uv_to_px(MapProjection.to_uv(lat, long, cfg), rect)


func _draw_phen_layer(rect: Rect2, cfg: Dictionary, font: Font) -> void:
	var arr := _phen_list()
	for pi in arr.size():
		var e: Dictionary = arr[pi] if typeof(arr[pi]) == TYPE_DICTIONARY else {}
		var routes := _routes_of(e)
		var col: Color = MAP_ROUTE_COLS[pi % MAP_ROUTE_COLS.size()]
		var selected_phen := pi == _map_mphen
		for ri in routes.size():
			if typeof(routes[ri]) != TYPE_DICTIONARY:
				continue  # 损坏路线条目跳过（批N 启动容错）
			var route: Dictionary = routes[ri]
			var sel := selected_phen and ri == _map_mroute
			var line_col := col if selected_phen else Color(col, 0.3)
			var geo: Dictionary = _route_geo_target(route) if sel else route
			var parsed_r: Dictionary = WeatherEngine._parse_route_verts(str(geo.get("d", "")))
			var verts: PackedVector2Array = parsed_r["verts"]
			if verts.is_empty():
				continue
			# 批W 勘误：路线层此前只连顶点——C 曲线段被画成直线；改按采样段绘制
			var prev := Vector2.ZERO
			var has_prev := false
			for si in (parsed_r["segs"] as Array).size():
				var spts: PackedVector2Array = (parsed_r["segs"] as Array)[si]
				var spoly := PackedVector2Array()
				for q in spts:
					var lls := _route_norm_to_ll(q, cfg)
					spoly.append(_ll_px(lls.x, lls.y, rect, cfg))
				for k in range(1, spoly.size()):
					if not has_prev:
						prev = spoly[0]
						has_prev = true
					if prev.distance_to(spoly[k]) < rect.size.x * 0.6:
						map_view.draw_line(prev, spoly[k], line_col, 3.0 if sel else 1.5)
					prev = spoly[k]
			if str(geo.get("d", "")).strip_edges().to_upper().ends_with("Z") and verts.size() >= 2:
				var llc := _route_norm_to_ll(verts[verts.size() - 1], cfg)
				var llf := _route_norm_to_ll(verts[0], cfg)
				map_view.draw_line(_ll_px(llc.x, llc.y, rect, cfg),
						_ll_px(llf.x, llf.y, rect, cfg), line_col, 3.0 if sel else 1.5)
			if sel:
				for k in verts.size():
					var ll2 := _route_norm_to_ll(verts[k], cfg)
					var pos := _ll_px(ll2.x, ll2.y, rect, cfg)
					if _map_drag_node == "pnode:%d:%d" % [ri, k]:
						var ll3 := _route_norm_to_ll(_map_drag_pt, cfg)
						pos = _ll_px(ll3.x, ll3.y, rect, cfg)
					map_view.draw_circle(pos, 6.0, MAP_HANDLE)
					map_view.draw_arc(pos, 6.0, 0, TAU, 20, Color(0, 0, 0, 0.7), 1.5)
			if sel:
				# 批Y：起点标记（气候路径从何而起一目了然——首锚即行进起点）
				var ll0 := _route_norm_to_ll(verts[0], cfg)
				var pos0 := _ll_px(ll0.x, ll0.y, rect, cfg)
				map_view.draw_rect(Rect2(pos0 - Vector2(8, 8), Vector2(16, 16)),
						Color(0.98, 0.95, 0.75), true)
				map_view.draw_rect(Rect2(pos0 - Vector2(8, 8), Vector2(16, 16)),
						Color(0, 0, 0, 0.85), false, 1.5)
				_draw_map_label(font, pos0 + Vector2(11, -16), UiText.t("起"), Color(1, 0.95, 0.6))
			if selected_phen:
				var lle := _route_norm_to_ll(verts[verts.size() - 1], cfg)
				_draw_map_label(font, _ll_px(lle.x, lle.y, rect, cfg) + Vector2(8, -6),
						"%s·路线%d" % [str(e.get("id", "")), ri], col)


func _routes_of(e: Dictionary) -> Array:
	var rv: Variant = e.get("routes")
	return rv if typeof(rv) == TYPE_ARRAY else []


func _draw_fac_layer(rect: Rect2, cfg: Dictionary, font: Font) -> void:
	var arr := _gf_list()
	for fi in arr.size():
		var f: Dictionary = arr[fi]
		var sh: Dictionary = f.get("shape", {}) if typeof(f.get("shape")) == TYPE_DICTIONARY else {}
		var parsed: Dictionary = WeatherEngine._parse_path_pts(str(sh.get("path", "")))
		var pts: PackedVector2Array = parsed["pts"]  # 世界度坐标 (x=经度, y=纬度)
		if pts.is_empty():
			continue
		var sel := fi == _map_mfac
		var col := Color(0.98, 0.8, 0.35, 0.9) if sel else Color(0.9, 0.75, 0.45, 0.4)
		var poly := PackedVector2Array()
		for q in pts:
			poly.append(_ll_px(q.y, q.x, rect, cfg))
		if bool(parsed["closed"]) and poly.size() >= 3:
			map_view.draw_colored_polygon(poly, Color(col, 0.14))
			var ring := PackedVector2Array(poly)
			ring.append(poly[0])
			map_view.draw_polyline(ring, col, 2.0 if sel else 1.2)
		else:
			for k in range(1, poly.size()):
				if poly[k - 1].distance_to(poly[k]) < rect.size.x * 0.6:
					map_view.draw_line(poly[k - 1], poly[k], col, 2.0 if sel else 1.2)
		if sel:
			var verts: PackedVector2Array = WeatherEngine._parse_route_verts(str(sh.get("path", "")))["verts"]
			for k in verts.size():
				var pos := _ll_px(verts[k].y, verts[k].x, rect, cfg)
				if _map_drag_node == "fnode:%d" % k:
					pos = _ll_px(_map_drag_pt.y, _map_drag_pt.x, rect, cfg)
				map_view.draw_circle(pos, 6.0, MAP_HANDLE)
				map_view.draw_arc(pos, 6.0, 0, TAU, 20, Color(0, 0, 0, 0.7), 1.5)
			_draw_map_label(font, poly[0] + Vector2(8, -6), str(f.get("id", "")), col)


func _svg_node_uv(v: Vector2, space: String, anchor: Vector2, cfg: Dictionary, rect: Rect2) -> Vector2:
	if space == "route":
		return _route_uv(v, cfg)
	if space == "km":
		var lat := anchor.x + v.y / 110.57
		var lon := anchor.y + v.x / (111.32 * cos(deg_to_rad(clampf(lat, -89.0, 89.0))))
		return MapProjection.to_uv(lat, lon, cfg)
	return MapProjection.to_uv(v.y, v.x, cfg)


## 因子几何条目（批Q 资产化）：shape.asset → SVG 资产库条目；否则返回内联 shape。
func _factor_shape_entry(f: Dictionary) -> Dictionary:
	var sh: Dictionary = f.get("shape", {}) if typeof(f.get("shape")) == TYPE_DICTIONARY else {}
	var aid := str(sh.get("asset", ""))
	if not aid.is_empty():
		for a in _svg_list():
			if typeof(a) == TYPE_DICTIONARY and str(a.get("id", "")) == aid:
				var out: Dictionary = a.duplicate()
				out["stroke_deg"] = sh.get("stroke_deg", 1.0)
				return out
	return sh


## 路线几何目标（批Q 资产化）：route.asset 绑定的资产条目；否则路线本身。
func _route_geo_target(route: Dictionary) -> Dictionary:
	var aid := str(route.get("asset", ""))
	if not aid.is_empty():
		for a in _svg_list():
			if typeof(a) == TYPE_DICTIONARY and str(a.get("id", "")) == aid:
				return a
	return route


# —— 地图改版第一批（批复实现案）：页面只留层勾选与按钮；编辑控件迁入子窗口 ——

var map_edit_win: Window = null
var map_cal_win: Window = null
var map_edit_rows: VBoxContainer = null


func _map_win(title: String, size: Vector2i) -> Dictionary:
	var win := Window.new()
	win.title = UiText.t(title)
	win.size = size
	win.visible = false  # 批T：仅按钮呼出——启动时不再自动出现（批T 用户反馈）
	win.close_requested.connect(func() -> void: win.hide())
	add_child(win)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 6)
	win.add_child(box)
	return {"win": win, "box": box}


## 批复案第一批：节点编辑子窗（对象/路径/节点行）+ 标定子窗（点选/微调）；
## 控件运行时从地图行迁入（onready 引用不变），页面本体只留层勾选+追加开关+按钮。
func _build_map_subwindows() -> void:
	if map_edit_win != null:
		return
	var e := _map_win("节点 / 路径编辑", Vector2i(920, 620))
	map_edit_win = e["win"]
	map_edit_rows = e["box"]
	for n: Control in [map_phen_pick, map_route_pick,
			map_fac_pick, map_svg_space_pick, map_svg_pick,
			map_node_rows]:
		var src := n.get_parent() as Container
		if src != null:
			src.remove_child(n)
			map_edit_rows.add_child(n)
	var hint := Label.new()
	hint.text = UiText.t("选择：拖锚/柄编辑（选中锚才显示柄）；钢笔：单击=角点、按拖=平滑锚；「保存层编辑」在地图页")
	hint.modulate = Color(0.72, 0.78, 0.88)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	map_edit_rows.add_child(hint)
	var prow := HBoxContainer.new()
	prow.add_theme_constant_override("separation", 6)
	var endp := Button.new()
	endp.text = UiText.t("结束绘制（回选择）")
	endp.pressed.connect(func() -> void:
		map_tool_pick.select(0)
		_map_tool = "select"
		map_view.queue_redraw())
	prow.add_child(endp)
	var closep := Button.new()
	closep.text = UiText.t("闭合路径")
	closep.pressed.connect(func() -> void: _pen_close(_geo_target()))
	prow.add_child(closep)
	var phint := Label.new()
	phint.text = UiText.t("钢笔口诀：单击=角点锚；按下拖动=平滑锚（柄对称，PS 手感）；Alt+拖柄=断开对称；双击锚=平滑↔转角；悬停起点圆圈单击=闭合")
	phint.modulate = Color(0.72, 0.78, 0.88)
	phint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	prow.add_child(phint)
	map_edit_rows.add_child(prow)
	var c := _map_win("标定（赤道 / 0° 经线）", Vector2i(560, 300))
	map_cal_win = c["win"]
	var cbox: VBoxContainer = c["box"]
	for n: Control in [map_pick_zero_btn, map_equator_btn]:
		var src2 := n.get_parent() as Container
		if src2 != null:
			src2.remove_child(n)
			cbox.add_child(n)
	var chint := Label.new()
	chint.text = UiText.t("点选后线即锚定到像素；±1/±10 逐像素微调；度数同步派生，保存落盘世界")
	chint.modulate = Color(0.72, 0.78, 0.88)
	chint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	cbox.add_child(chint)
	# 像素线标定（批T-2/批V）：两行 = 0° 经线 / 赤道，各带 ±1/±10 与只读换算对照
	for cfg_v in [["prime", "0° 经线"], ["equator", "赤道"]]:
		var crow := HBoxContainer.new()
		crow.add_theme_constant_override("separation", 4)
		var clab := Label.new()
		clab.text = UiText.t(str(cfg_v[1]))
		clab.custom_minimum_size = Vector2(64, 0)
		crow.add_child(clab)
		for step in [-10.0, -1.0, 1.0, 10.0]:
			var nb := Button.new()
			nb.text = ("+" if step > 0 else "−") + str(int(absf(step)))
			nb.pressed.connect(_cal_nudge.bind(str(cfg_v[0]), step))
			crow.add_child(nb)
		var info := Label.new()
		info.modulate = Color(0.72, 0.78, 0.88)
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		crow.add_child(info)
		cbox.add_child(crow)
		if str(cfg_v[0]) == "prime":
			cal_prime_info = info
		else:
			cal_equator_info = info


func _on_map_edit_win() -> void:
	_build_map_subwindows()
	map_edit_win.popup_centered()


func _on_map_cal_win() -> void:
	_build_map_subwindows()
	_cal_refresh_labels()
	map_cal_win.popup_centered()


## 像素线标定（批T-2/批V）：px 为锚，度数同步派生——缩放/平移不漂移。
func _cal_apply_prime(px: float) -> void:
	var cfg := _map_cfg()
	if map_texture == null:
		return
	var u := clampf(px / float(map_texture.get_width()), 0.0, 1.0)
	var err_lon := MapProjection.from_uv(Vector2(u, 0.5), cfg).y
	cfg["center_long"] = _round2(MapProjection.wrap_long(float(cfg["center_long"]) - err_lon))
	cfg["prime_px"] = px
	cfg["pixel_anchored"] = true
	_sync_map_controls(false)
	map_view.queue_redraw()


func _cal_apply_equator(py: float) -> void:
	if map_texture == null:
		return
	_apply_equator_window(py / float(map_texture.get_height()), _map_cfg())
	_map_cfg()["equator_px"] = py
	_map_cfg()["pixel_anchored"] = true


func _cal_nudge(which: String, dpx: float) -> void:
	var cfg := _map_cfg()
	if map_texture == null:
		_set_status(UiText.t("先在「世界」页加载参考图，再标定"))
		return
	if which == "prime":
		_cal_apply_prime(float(cfg.get("prime_px", float(map_texture.get_width()) * 0.5)) + dpx)
	else:
		_cal_apply_equator(float(cfg.get("equator_px", float(map_texture.get_height()) * 0.5)) + dpx)
	_cal_refresh_labels()
	_set_status(UiText.t("已微调像素线（度数同步派生；「保存」落盘世界）"))


func _cal_refresh_labels() -> void:
	if cal_prime_info == null or cal_equator_info == null:
		return
	var cfg := _map_cfg()
	if map_texture == null:
		cal_prime_info.text = UiText.t("（未加载参考图）")
		cal_equator_info.text = UiText.t("（未加载参考图）")
		return
	var anchored := "　" + UiText.t("已锚定像素") if bool(cfg.get("pixel_anchored", false)) else ""
	cal_prime_info.text = UiText.f("px %d → 中央经线 %.2f°%s",
			[int(cfg.get("prime_px", float(map_texture.get_width()) * 0.5)),
			float(cfg.get("center_long", 0.0)), anchored])
	cal_equator_info.text = UiText.f("px %d → 上缘 %.2f° / 下缘 %.2f°%s",
			[int(cfg.get("equator_px", float(map_texture.get_height()) * 0.5)),
			float(cfg.get("lat_top", 90.0)), float(cfg.get("lat_bottom", -90.0)), anchored])


# —— 批U：锚模型（贝塞尔控制柄）与统一几何目标 ——

## d → 锚模型 / 锚模型 → d（批U）：实现为 WeatherEngine 静态（selftest 直测）；
## 编辑器留薄包装。
func _parse_anchors(d: String) -> Dictionary:
	return WeatherEngine._parse_anchors(d)


func _d_from_anchors(anchors: Array, closed: bool, fmt: String) -> String:
	return WeatherEngine._d_from_anchors(anchors, closed, fmt)


## 当前统一几何目标（路线/SVG 资产/因子几何共用一套钢笔与选择交互）：
## {kind: "phen"|"fac"|"svg", obj: Dictionary(承载 d/path 的字典), route: Dictionary(仅路线)}。
## 优先级与 _map_hit 同序：现象路线 → 因子 → SVG 资产。
func _geo_target() -> Dictionary:
	if _map_layer_phen and _ed_map_phen_ok():
		var route := _map_sel_route_dict()
		if not route.is_empty():
			return {"kind": "phen", "obj": _route_geo_target(route), "route": route}
	if _map_layer_fac and _ed_map_fac_ok():
		var f := _map_sel_factor()
		if not f.is_empty():
			var sh: Dictionary = f.get("shape", {}) if typeof(f.get("shape")) == TYPE_DICTIONARY else {}
			if not sh.is_empty():
				return {"kind": "fac", "obj": f, "route": {}}
	if _map_layer_svg and _ed_map_fac_ok():
		var a := _map_sel_asset()
		if not a.is_empty():
			return {"kind": "svg", "obj": a, "route": {}}
	return {}


func _geo_d(t: Dictionary) -> String:
	if t.is_empty():
		return ""
	if str(t.get("kind")) == "fac":
		var f: Dictionary = t["obj"]
		var sh: Dictionary = f.get("shape", {}) if typeof(f.get("shape")) == TYPE_DICTIONARY else {}
		return str(sh.get("path", ""))
	return str((t["obj"] as Dictionary).get("d", ""))


## 写回 d（路线未绑资产时写路线自身并同步 ann；绑资产写资产；因子写 shape.path）。
func _geo_set_d(t: Dictionary, d: String) -> void:
	if t.is_empty():
		return
	var kind := str(t.get("kind"))
	var obj: Dictionary = t["obj"]
	if kind == "fac":
		if typeof(obj.get("shape")) != TYPE_DICTIONARY:
			obj["shape"] = {}
		obj["shape"]["path"] = d
	elif kind == "phen":
		var route: Dictionary = t["route"]
		if obj != route and not str(obj.get("id", "")).is_empty():
			obj["d"] = d  # 绑定的 SVG 资产承载几何；ann 仍在路线条目上
			var ann_v: Variant = route.get("ann")
			var ann: Array = ann_v if typeof(ann_v) == TYPE_ARRAY else []
			if not ann.is_empty():
				var vn: PackedVector2Array = WeatherEngine._parse_route_verts(d)["verts"]
				while ann.size() < vn.size():
					ann.append({"dur": 24, "w": 0})
				while ann.size() > vn.size():
					ann.pop_back()
				route["ann"] = ann
		else:
			route["d"] = d
			_route_ann_sync(route)
	else:
		obj["d"] = d


func _geo_closed(t: Dictionary) -> bool:
	return _geo_d(t).strip_edges().to_upper().ends_with("Z")


## 空间口径：路线=route 归一化；因子=deg；资产=自身 space 字段。
func _geo_space(t: Dictionary) -> String:
	if t.is_empty():
		return "route"
	var kind := str(t.get("kind"))
	if kind == "phen":
		return "route"
	if kind == "fac":
		return "deg"
	return _asset_space(t["obj"])


func _geo_fmt(t: Dictionary) -> String:
	var sp := _geo_space(t)
	return "%.4f" if sp == "route" else ("%.2f" if sp == "km" else "%.3f")


## 目标坐标 → 屏幕像素（各空间各自的换算，与图层绘制同式）。
func _geo_val_to_px(v: Vector2, t: Dictionary, rect: Rect2) -> Vector2:
	var sp := _geo_space(t)
	var cfg := _map_cfg()
	if sp == "route":
		return _ll_px(_route_norm_to_ll(v, cfg).x, _route_norm_to_ll(v, cfg).y, rect, cfg)
	if sp == "km":
		var anchor := MapProjection.from_uv(_px_to_uv(map_view.size * 0.5, rect), cfg)
		return _svg_draw_ll(v, "km", rect, cfg, anchor)
	return _ll_px(v.y, v.x, rect, cfg)  # deg：(x=经度, y=纬度)


## 屏幕像素(uv) → 目标坐标。
func _geo_uv_to_val(uv: Vector2, t: Dictionary) -> Vector2:
	var sp := _geo_space(t)
	if sp == "route":
		return _svg_uv_to_val(uv, "route", Vector2.ZERO)
	if sp == "km":
		var anchor := MapProjection.from_uv(_px_to_uv(map_view.size * 0.5, _map_rect()), _map_cfg())
		return _svg_uv_to_val(uv, "km", anchor)
	return _svg_uv_to_val(uv, "deg", Vector2.ZERO)


# —— 批V：锚浮窗（显示选中锚；◀▶ 左右切换目标点；路线锚带 dur/w）——

var geo_float_win: Window = null
var geo_float_box: VBoxContainer = null


func _build_geo_float_win() -> void:
	geo_float_win = Window.new()
	geo_float_win.title = UiText.t("锚")
	geo_float_win.size = Vector2i(340, 0)  # 高度随内容
	geo_float_win.visible = false  # 仅选中锚时出现（批V）
	geo_float_win.close_requested.connect(func() -> void:
		geo_float_win.hide()
		_geo_sel = -1
		map_view.queue_redraw())
	add_child(geo_float_win)
	geo_float_win.position = Vector2(360, 140)
	geo_float_box = VBoxContainer.new()
	geo_float_box.set_anchors_preset(Control.PRESET_FULL_RECT)
	geo_float_box.add_theme_constant_override("separation", 4)
	geo_float_win.add_child(geo_float_box)


## 选中锚变化/写回后重建浮窗内容（高频写回只走 queue_redraw，不重建）。
func _geo_float_refresh() -> void:
	var tf := _geo_target()
	var anch: Array = []
	if not tf.is_empty():
		anch = _parse_anchors(_geo_d(tf))["anchors"]
	if _geo_sel < 0 or _geo_sel >= anch.size():
		if geo_float_win != null and geo_float_win.visible:
			geo_float_win.hide()
		return
	if geo_float_win == null:
		_build_geo_float_win()
	geo_float_win.title = UiText.f("锚 %d / %d", [_geo_sel + 1, anch.size()])
	_clear_children(geo_float_box)
	var a: Dictionary = anch[_geo_sel]
	# ◀ ▶（批复口径：左/右切换目标点）
	var nav := HBoxContainer.new()
	var prev := Button.new()
	prev.text = "◀"
	prev.pressed.connect(func() -> void:
		_geo_sel = (_geo_sel - 1 + anch.size()) % anch.size()
		_geo_float_refresh())
	nav.add_child(prev)
	var idx_lab := Label.new()
	var badge := " · " + UiText.t("起点") if (_geo_space(tf) == "route" and _geo_sel == 0) else ""
	idx_lab.text = UiText.f("锚 %d（◀▶切换）%s", [_geo_sel + 1, badge])
	idx_lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	idx_lab.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	nav.add_child(idx_lab)
	var next := Button.new()
	next.text = "▶"
	next.pressed.connect(func() -> void:
		_geo_sel = (_geo_sel + 1) % anch.size()
		_geo_float_refresh())
	nav.add_child(next)
	geo_float_box.add_child(nav)
	# 坐标（随空间）；写回走锚模型，不打断输入
	var write_pos := func(v: Vector2) -> void:
		anch[_geo_sel]["pos"] = v
		_geo_set_d(tf, _d_from_anchors(anch, _geo_closed(tf), _geo_fmt(tf)))
		map_view.queue_redraw()
	var sp := _geo_space(tf)
	var pos_row := HBoxContainer.new()
	pos_row.add_theme_constant_override("separation", 4)
	if sp == "km":
		var ek := Label.new()
		ek.text = UiText.t("东km")
		pos_row.add_child(ek)
		var es := SpinBox.new()
		es.min_value = -20000.0
		es.max_value = 20000.0
		es.step = 1.0
		es.value = (a["pos"] as Vector2).x
		es.value_changed.connect(func(v: float) -> void: write_pos.call(Vector2(v, (anch[_geo_sel]["pos"] as Vector2).y)))
		pos_row.add_child(es)
		var nk := Label.new()
		nk.text = UiText.t("北km")
		pos_row.add_child(nk)
		var ns := SpinBox.new()
		ns.min_value = -20000.0
		ns.max_value = 20000.0
		ns.step = 1.0
		ns.value = (a["pos"] as Vector2).y
		ns.value_changed.connect(func(v: float) -> void: write_pos.call(Vector2((anch[_geo_sel]["pos"] as Vector2).x, v)))
		pos_row.add_child(ns)
	elif sp == "deg":
		var lat_l := Label.new()
		lat_l.text = UiText.t("纬度")
		pos_row.add_child(lat_l)
		var lats := SpinBox.new()
		lats.min_value = -90.0
		lats.max_value = 90.0
		lats.step = 0.01
		lats.value = (a["pos"] as Vector2).y
		lats.value_changed.connect(func(v: float) -> void: write_pos.call(Vector2((anch[_geo_sel]["pos"] as Vector2).x, v)))
		pos_row.add_child(lats)
		var lon_l := Label.new()
		lon_l.text = UiText.t("经度")
		pos_row.add_child(lon_l)
		var lons := SpinBox.new()
		lons.min_value = -180.0
		lons.max_value = 180.0
		lons.step = 0.01
		lons.value = (a["pos"] as Vector2).x
		lons.value_changed.connect(func(v: float) -> void: write_pos.call(Vector2(v, (anch[_geo_sel]["pos"] as Vector2).y)))
		pos_row.add_child(lons)
	else:
		var xl := Label.new()
		xl.text = "x"
		pos_row.add_child(xl)
		var xs := SpinBox.new()
		xs.min_value = 0.0
		xs.max_value = 1.0
		xs.step = 0.001
		xs.value = (a["pos"] as Vector2).x
		xs.value_changed.connect(func(v: float) -> void: write_pos.call(Vector2(v, (anch[_geo_sel]["pos"] as Vector2).y)))
		pos_row.add_child(xs)
		var yl := Label.new()
		yl.text = "y"
		pos_row.add_child(yl)
		var ys := SpinBox.new()
		ys.min_value = 0.0
		ys.max_value = 1.0
		ys.step = 0.001
		ys.value = (a["pos"] as Vector2).y
		ys.value_changed.connect(func(v: float) -> void: write_pos.call(Vector2((anch[_geo_sel]["pos"] as Vector2).x, v)))
		pos_row.add_child(ys)
	geo_float_box.add_child(pos_row)
	# 路线锚专属：dur / w（ann[k]）
	if str(tf.get("kind")) == "phen":
		var route: Dictionary = tf["route"]
		var ann_v: Variant = route.get("ann")
		var ann: Array = ann_v if typeof(ann_v) == TYPE_ARRAY else []
		if _geo_sel < ann.size():
			var ann_row := HBoxContainer.new()
			ann_row.add_theme_constant_override("separation", 4)
			var dl := Label.new()
			dl.text = UiText.t("到下一点(h)")
			ann_row.add_child(dl)
			var dspin := SpinBox.new()
			dspin.min_value = 0.0
			dspin.max_value = 100000.0
			dspin.step = 1.0
			dspin.custom_minimum_size = Vector2(96, 0)
			dspin.value = float((ann[_geo_sel] as Dictionary).get("dur", 0.0))
			dspin.value_changed.connect(func(v: float) -> void:
				(ann[_geo_sel] as Dictionary)["dur"] = int(round(v))
				map_view.queue_redraw())
			ann_row.add_child(dspin)
			var wl := Label.new()
			wl.text = UiText.t("偏差km")
			ann_row.add_child(wl)
			var wspin := SpinBox.new()
			wspin.min_value = 0.0
			wspin.max_value = 5000.0
			wspin.step = 1.0
			wspin.custom_minimum_size = Vector2(84, 0)
			wspin.value = float((ann[_geo_sel] as Dictionary).get("w", 0.0))
			wspin.value_changed.connect(func(v: float) -> void:
				(ann[_geo_sel] as Dictionary)["w"] = int(round(v))
				map_view.queue_redraw())
			ann_row.add_child(wspin)
			geo_float_box.add_child(ann_row)
	# 平滑 / 删除 / 关闭
	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 4)
	var sm := Button.new()
	sm.text = UiText.t("平滑")
	sm.pressed.connect(func() -> void: _geo_toggle_smooth(tf, _geo_sel))
	btn_row.add_child(sm)
	var del := Button.new()
	del.text = UiText.t("删除锚")
	del.pressed.connect(func() -> void: _geo_delete_anchor(tf, _geo_sel))
	btn_row.add_child(del)
	var cls := Button.new()
	cls.text = UiText.t("关闭")
	cls.pressed.connect(func() -> void:
		geo_float_win.hide()
		_geo_sel = -1
		map_view.queue_redraw())
	btn_row.add_child(cls)
	geo_float_box.add_child(btn_row)
	if not geo_float_win.visible:
		geo_float_win.popup()


## 批X：PS 手感键盘——Esc 停止新点绘制；Enter 曲线成形（中止钢笔接续）。
func _unhandled_key_input(event: InputEvent) -> void:
	if event is InputEventKey and (event as InputEventKey).pressed \
			and not (event as InputEventKey).echo:
		var code: int = (event as InputEventKey).keycode
		if _map_tool == "pen" and (code == KEY_ESCAPE or code == KEY_ENTER or code == KEY_KP_ENTER):
			map_tool_pick.select(0)
			_map_tool = "select"
			map_view.queue_redraw()
			_set_status(UiText.t("钢笔已收笔（Esc/Enter）：选择模式拖锚/柄，或再切钢笔续画"))


## 续画（批Y 批复）：Esc 后 Ctrl+点击端点即可继续——从末锚直接续；从首锚续则反转
## 路线（行进方向随之反转——ann 同步翻转并明示警告）。切到钢笔继续落点。
func _geo_resume_pen(t: Dictionary, k: int) -> void:
	var parsed: Dictionary = _parse_anchors(_geo_d(t))
	var anch: Array = parsed["anchors"]
	var n := anch.size()
	if n == 0:
		return
	if n >= 2 and k == 0:
		anch.reverse()
		for a2 in anch:
			var ho: Vector2 = a2["h_out"]
			a2["h_out"] = a2["h_in"]
			a2["h_in"] = ho
		_geo_set_d(t, _d_from_anchors(anch, bool(parsed["closed"]), _geo_fmt(t)))
		if str(t.get("kind")) == "phen":
			# 路线 ann 随锚序翻转：新 ann[i] = 旧 ann[n-2-i]（dur「到下一点」语义保持）
			var route: Dictionary = t["route"]
			var ann_v: Variant = route.get("ann")
			var ann: Array = ann_v if typeof(ann_v) == TYPE_ARRAY else []
			var n2 := ann.size()
			if n2 >= 2:
				var out: Array = []
				for i in n2:
					var src: int = n2 - 2 - i if i < n2 - 1 else n2 - 1
					out.append(ann[src] if 0 <= src and src < n2 else {"dur": 24, "w": 0})
				route["ann"] = out
		_refresh_map_layers()
		_set_status(UiText.t("已从起点端续画：路线反转——行进方向随之反转（ann 已同步）"))
	map_tool_pick.select(1)
	_map_tool = "pen"
	_geo_sel = n - 1
	_geo_float_refresh()
	map_view.queue_redraw()


## Ctrl+按锚：整体移动图形（批W 批复「Ctrl 键拖动整个图形」）——三空间通用。
func _begin_geo_shape_drag(hit: String, mb: InputEventMouseButton, rect: Rect2) -> void:
	_map_drag = "geo_shape"
	_map_drag_node = hit
	var t := _geo_target()
	var anch: Array = _parse_anchors(_geo_d(t))["anchors"]
	var ki := int(hit.get_slice(":", 1))
	_map_shape_start_anchors = anch.duplicate(true)
	_map_shape_grab_mouse_val = _geo_uv_to_val(_px_to_uv(mb.position, rect), t)
	_geo_sel = ki
	_geo_float_refresh()


## 锚平滑↔转角（D2：节点表按钮 + 画布双击同走这里）。平滑=沿邻锚方向合成对称柄
## （长度取邻距的 0.45 倍封顶，确定性）；转角=收柄。
func _geo_toggle_smooth(t: Dictionary, k: int) -> void:
	if t.is_empty():
		return
	var parsed: Dictionary = _parse_anchors(_geo_d(t))
	var anch: Array = parsed["anchors"]
	var closed: bool = parsed["closed"]
	if k < 0 or k >= anch.size():
		return
	var a: Dictionary = anch[k]
	if (a["h_out"] as Vector2) != Vector2.ZERO or (a["h_in"] as Vector2) != Vector2.ZERO:
		a["h_out"] = Vector2.ZERO
		a["h_in"] = Vector2.ZERO
		_set_status(UiText.f("锚 %d → 转角", [k]))
	else:
		var n := anch.size()
		var has_prev := closed or k > 0
		var has_next := closed or k < n - 1
		var dir := Vector2.ZERO
		var min_d := 1.0e9
		if has_prev:
			var pp: Vector2 = (anch[(k - 1 + n) % n]["pos"] as Vector2) - (a["pos"] as Vector2)
			dir += pp
			min_d = minf(min_d, pp.length())
		if has_next:
			var nn: Vector2 = (anch[(k + 1) % n]["pos"] as Vector2) - (a["pos"] as Vector2)
			dir += nn
			min_d = minf(min_d, nn.length())
		if dir == Vector2.ZERO:
			dir = Vector2(1, 0)
		var h := dir.normalized() * (min_d * 0.45 if min_d < 1.0e8 else 1.0)
		a["h_out"] = h
		a["h_in"] = -h
		_set_status(UiText.f("锚 %d → 平滑（拖柄可调，Alt 断开对称）", [k]))
	_geo_set_d(t, _d_from_anchors(anch, closed, _geo_fmt(t)))
	_refresh_map_layers()


## 删锚（前后段自动缝合；锚模型重发 d，曲线柄保留）。
func _geo_delete_anchor(t: Dictionary, k: int) -> void:
	if t.is_empty():
		return
	var parsed: Dictionary = _parse_anchors(_geo_d(t))
	var anch: Array = parsed["anchors"]
	if k < 0 or k >= anch.size() or anch.size() <= 1:
		return
	anch.remove_at(k)
	_geo_set_d(t, _d_from_anchors(anch, parsed["closed"], _geo_fmt(t)))
	if _geo_sel >= anch.size():
		_geo_sel = -1
	_refresh_map_layers()
	_set_status(UiText.t("已删除锚（记得保存）"))


## 钢笔落锚：pos=按下点（PS 口径：锚钉在按下处，拖出的是柄）。
## smooth_handle=Vector2.ZERO → 角点；否则 h_out=smooth_handle、h_in=−smooth_handle。
func _pen_place(t: Dictionary, pos: Vector2, smooth_handle: Vector2) -> void:
	if t.is_empty():
		return
	var parsed: Dictionary = _parse_anchors(_geo_d(t))
	var anch: Array = parsed["anchors"]
	anch.append({"pos": pos, "h_out": smooth_handle, "h_in": -smooth_handle})
	_geo_set_d(t, _d_from_anchors(anch, false, _geo_fmt(t)))
	_geo_sel = anch.size() - 1
	_refresh_map_layers()


## 闭合路径（Z）。
func _pen_close(t: Dictionary) -> void:
	if t.is_empty():
		return
	if _geo_space(t) == "route":
		_set_status(UiText.t("运动层不闭合——路线是一去不返的开放路径"))
		return
	var parsed: Dictionary = _parse_anchors(_geo_d(t))
	if (parsed["anchors"] as Array).size() < 3:
		_set_status(UiText.t("至少 3 个锚才能闭合"))
		return
	if bool(parsed["closed"]):
		_set_status(UiText.t("路径已闭合"))
		return
	_geo_set_d(t, _d_from_anchors(parsed["anchors"], true, _geo_fmt(t)))
	_refresh_map_layers()
	_set_status(UiText.t("已闭合路径（记得保存）"))


## 线段命中（批X PS 手感）：距采样曲线 ≤6px 处返回其所属段（si→si+1）。
func _map_hit_geo_seg(pos: Vector2, rect: Rect2) -> String:
	var t := _geo_target()
	if t.is_empty():
		return ""
	var parsed: Dictionary = WeatherEngine._parse_route_verts(_geo_d(t))
	var segs: Array = parsed["segs"]
	var best_d := 6.0
	var best_i := -1
	for si in segs.size():
		var spts: PackedVector2Array = segs[si]
		for j in range(1, spts.size()):
			var a_px := _geo_val_to_px(spts[j - 1], t, rect)
			var b_px := _geo_val_to_px(spts[j], t, rect)
			var q := Geometry2D.get_closest_point_to_segment(pos, a_px, b_px)
			var dd := q.distance_to(pos)
			if dd <= best_d:
				best_d = dd
				best_i = si
	return "gseg:%d" % best_i if best_i >= 0 else ""


## 选中锚的控制柄命中（柄只画在选中锚上——PS 口径）。
func _map_hit_geo_handle(pos: Vector2, rect: Rect2) -> String:
	var t := _geo_target()
	if t.is_empty() or _geo_sel < 0:
		return ""
	var anch: Array = _parse_anchors(_geo_d(t))["anchors"]
	if _geo_sel >= anch.size():
		return ""
	var a: Dictionary = anch[_geo_sel]
	for side in ["out", "in"]:
		var h: Vector2 = a.get("h_" + side, Vector2.ZERO)
		if h == Vector2.ZERO:
			continue
		var tip := _geo_val_to_px((a["pos"] as Vector2) + h, t, rect)
		if tip.distance_to(pos) <= 8.0:
			return "ghandle:" + side
	return ""


## 控制柄拖动写回：无 Alt=对称（对侧镜像——PS 再次拖动恢复对称）；Alt（D1）=断开只动一侧。
func _geo_handle_writeback(side: String) -> void:
	var t := _geo_target()
	if t.is_empty() or _geo_sel < 0:
		return
	var parsed: Dictionary = _parse_anchors(_geo_d(t))
	var anch: Array = parsed["anchors"]
	if _geo_sel >= anch.size():
		return
	var a: Dictionary = anch[_geo_sel]
	var h: Vector2 = (_map_drag_pt as Vector2) - (a["pos"] as Vector2)
	a["h_" + side] = h
	if not Input.is_key_pressed(KEY_ALT):
		a["h_in" if side == "out" else "out"] = -h
	_geo_set_d(t, _d_from_anchors(anch, parsed["closed"], _geo_fmt(t)))
	_refresh_map_layers()
	_set_status(UiText.t("控制柄已调整（记得保存）"))


## 画布叠加层：选中锚的方向线+柄圆点；钢笔的起点闭合圈与橡皮筋/曲线预览。
func _draw_geo_overlays() -> void:
	if _map_tool == "select" and _geo_sel < 0:
		return
	var rect := _map_rect()
	if rect.size == Vector2.ZERO:
		return
	var t := _geo_target()
	if t.is_empty():
		return
	var parsed: Dictionary = _parse_anchors(_geo_d(t))
	var anch: Array = parsed["anchors"]
	if anch.is_empty():
		return
	if _geo_sel >= 0 and _geo_sel < anch.size():  # 批X：钢笔模式下点选锚同样显示柄
		var a: Dictionary = anch[_geo_sel]
		var apos: Vector2 = a["pos"]
		var dside := ""
		if _map_drag == "ghandle":
			dside = str(_map_drag_node).get_slice(":", 1)
		elif _map_drag == "snode" or _map_drag == "pnode" or _map_drag == "fnode":
			apos = _map_drag_pt  # 批W：拖动中的锚实时渲染（柄随动）
		var ap: Vector2 = _geo_val_to_px(apos, t, rect)
		for side in ["out", "in"]:
			var h: Vector2 = a.get("h_" + side, Vector2.ZERO)
			if h == Vector2.ZERO:
				continue
			var tip_val := apos + h
			if side == dside:
				tip_val = _map_drag_pt  # 批W：手柄拖动实时渲染（批复）
			var tip := _geo_val_to_px(tip_val, t, rect)
			map_view.draw_line(ap, tip, Color(0.95, 0.85, 0.4, 0.9), 1.2)
			map_view.draw_circle(tip, 4.0, Color(0.95, 0.85, 0.4))
		map_view.draw_rect(Rect2(ap - Vector2(5, 5), Vector2(10, 10)), Color(0.98, 0.95, 0.75), false, 2.0)
	if _map_tool == "pen" and not bool(parsed["closed"]):
		# 起点闭合指示（仅可闭合空间——运动层不闭合；批Y 勘误：预览线条所有空间都要）
		if _geo_space(t) != "route" and anch.size() >= 3 and _map_mouse_px.x >= 0:
			var fp := _geo_val_to_px(anch[0]["pos"], t, rect)
			var near := fp.distance_to(_map_mouse_px) <= 11.0
			map_view.draw_arc(fp, 8.0, 0.0, TAU, 24,
					Color(1, 1, 1, 0.95) if near else Color(1, 1, 1, 0.4), 1.6)
		# 橡皮筋：末锚 → 鼠标
		var last: Dictionary = anch[anch.size() - 1]
		if _map_mouse_px.x >= 0:
			map_view.draw_line(_geo_val_to_px(last["pos"], t, rect), _map_mouse_px,
					Color(1, 1, 1, 0.35), 1.0)
		# 拖动中的平滑锚预览：锚钉在按下处，柄拖到鼠标；c2=按下点−delta；8 采样同引擎
		if _map_drag == "pen":
			var delta: Vector2 = (_map_drag_pt as Vector2) - (_map_drag_start as Vector2)
			var c1: Vector2 = (last["pos"] as Vector2) + (last.get("h_out", Vector2.ZERO) as Vector2)
			var c2: Vector2 = (_map_drag_start as Vector2) - delta
			var prev_px := _geo_val_to_px(last["pos"], t, rect)
			for s in 8:
				var u := (s + 1) / 8.0
				var q := (last["pos"] as Vector2).lerp(c1, u).lerp(c1.lerp(c2, u), u)
				var cur := q.lerp(c2.lerp(_map_drag_start, u), u)
				var px := _geo_val_to_px(cur, t, rect)
				map_view.draw_line(prev_px, px, Color(1, 1, 1, 0.7), 1.4)
				prev_px = px
			map_view.draw_line(_geo_val_to_px(_map_drag_start, t, rect),
					_geo_val_to_px((_map_drag_start as Vector2) + delta, t, rect),
					Color(0.95, 0.85, 0.4, 0.9), 1.2)


# —— SVG 资产层（批Q 批复：SVG 独立存在、独立建/改/删，再分配给因子/运动/形状）——

const SVG_SPACES := [["route", "路线（归一化 0..1）"], ["deg", "因子（世界度）"], ["km", "现象形状（本地 km）"]]


func _svg_list() -> Array:
	var v: Variant = svg_doc.get("assets")
	return v if typeof(v) == TYPE_ARRAY else []


func _map_sel_asset() -> Dictionary:
	var arr := _svg_list()
	if _map_msvg >= 0 and _map_msvg < arr.size():
		var e: Variant = arr[_map_msvg]
		return e if typeof(e) == TYPE_DICTIONARY else {}
	return {}


func _asset_space(a: Dictionary) -> String:
	return str(a.get("space", "route"))


func _on_map_svg_layer_toggled(on: bool) -> void:
	if _map_syncing:
		return
	_map_layer_svg = on
	if on:
		_map_msvg = 0 if not _svg_list().is_empty() else -1
	_refresh_map_layers()


func _on_map_svg_picked(idx: int) -> void:
	if _map_syncing:
		return
	_map_msvg = idx if idx < 0 or map_svg_pick.get_item_metadata(idx) == null \
			else int(map_svg_pick.get_item_metadata(idx))  # 损坏条目跳行后：元数据 = 真实下标
	_refresh_map_layers()


# —— SVG 资源管理器（批T 批复：SVG 是独立资源——新建/打开编辑/查使用者/删除集中一窗）——

var svg_mgr_win: Window = null
var svg_mgr_rows: VBoxContainer = null
var svg_mgr_space_pick: OptionButton = null
var cal_prime_info: Label = null   # 标定子窗：0° 经线 px→度数只读对照
var cal_equator_info: Label = null # 标定子窗：赤道 px→度数只读对照
var _lib_sel := -1                 # 素材库选中行（绑定操作的目标）
var _lib_ffv_idx := -1             # 待导出 FFV 的素材下标
var _lib_ffv_dialog: FileDialog = null


func _on_svg_mgr_open() -> void:
	if svg_mgr_win == null:
		_build_svg_mgr_window()
	_rebuild_svg_mgr_rows()
	svg_mgr_win.popup_centered()


func _build_svg_mgr_window() -> void:
	svg_mgr_win = Window.new()
	svg_mgr_win.title = UiText.t("素材库（SVG 资产）")
	svg_mgr_win.size = Vector2i(880, 560)
	svg_mgr_win.visible = false  # 仅按钮呼出（批T）
	svg_mgr_win.close_requested.connect(func() -> void: svg_mgr_win.hide())
	add_child(svg_mgr_win)
	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_FULL_RECT)
	box.add_theme_constant_override("separation", 6)
	svg_mgr_win.add_child(box)
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 6)
	svg_mgr_space_pick = OptionButton.new()
	for sp in SVG_SPACES:
		svg_mgr_space_pick.add_item(UiText.t(str(sp[1])), 0)
		svg_mgr_space_pick.set_item_metadata(svg_mgr_space_pick.item_count - 1, str(sp[0]))
	svg_mgr_space_pick.select(0)
	top.add_child(svg_mgr_space_pick)
	var add_btn := Button.new()
	add_btn.text = UiText.t("＋新建")
	add_btn.focus_mode = Control.FOCUS_NONE  # 批Z：Enter 是画布快捷键，按钮不吃焦点
	add_btn.pressed.connect(_svg_mgr_create)
	top.add_child(add_btn)
	var binds := HBoxContainer.new()
	binds.add_theme_constant_override("separation", 4)
	for pair in [["route", "绑定到当前路线"], ["factor", "绑定到当前因子"], ["shape", "绑定到当前形状"]]:
		var bb := Button.new()
		bb.text = UiText.t(str(pair[1]))
		bb.tooltip_text = UiText.t("绑定选中素材；空间不符会被拒绝（路线=归一化，因子=世界度，形状=本地km）")
		bb.pressed.connect(_svg_lib_bind.bind(str(pair[0])))
		binds.add_child(bb)
	top.add_child(binds)
	var hint := Label.new()
	hint.text = UiText.t("素材库只浏览与选择；编辑在地图工具（双击素材行直达）")
	hint.modulate = Color(0.72, 0.78, 0.88)
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	top.add_child(hint)
	box.add_child(top)
	var ffv_dlg := FileDialog.new()
	ffv_dlg.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	ffv_dlg.access = FileDialog.ACCESS_FILESYSTEM
	ffv_dlg.title = UiText.t("导出素材 SVG（FFV）")
	ffv_dlg.filters = PackedStringArray([UiText.t("*.svg ; SVG（FFV）")])
	ffv_dlg.file_selected.connect(_svg_lib_ffv_export)
	add_child(ffv_dlg)
	_lib_ffv_dialog = ffv_dlg
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(scroll)
	svg_mgr_rows = VBoxContainer.new()
	svg_mgr_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	svg_mgr_rows.add_theme_constant_override("separation", 4)
	scroll.add_child(svg_mgr_rows)


func _svg_space_label(code: String) -> String:
	for pair in SVG_SPACES:
		if str(pair[0]) == code:
			return UiText.t(str(pair[1]))
	return code


func _svg_next_id(arr: Array) -> String:
	var ids := {}
	for a in arr:
		if typeof(a) == TYPE_DICTIONARY:
			ids[str(a.get("id", ""))] = true
	var n := arr.size() + 1
	while ids.has("svg%d" % n):
		n += 1
	return "svg%d" % n


## SVG 资产使用者查询（批T 批复「查询其使用者」）：现象路线 / 现象覆盖形状 / 因子几何。
func _svg_usage(aid: String) -> Array:
	var out: Array = []
	if aid.is_empty():
		return out
	for p in _phen_list():
		if typeof(p) != TYPE_DICTIONARY:
			continue  # 损坏条目跳过（批N 容错口径）
		var pid := str(p.get("id", ""))
		var routes: Variant = p.get("routes")
		if typeof(routes) == TYPE_ARRAY:
			for r in routes:
				if typeof(r) == TYPE_DICTIONARY and str(r.get("asset", "")) == aid:
					out.append(UiText.f("现象 %s·路线", [pid]))
					break
		var sh: Variant = p.get("shape")
		if typeof(sh) == TYPE_DICTIONARY and str(sh.get("type", "")) == "svg" \
				and str(sh.get("asset", "")) == aid:
			out.append(UiText.f("现象 %s·覆盖形状", [pid]))
	for f in _gf_list():
		if typeof(f) != TYPE_DICTIONARY:
			continue
		var fsh: Variant = f.get("shape")
		if typeof(fsh) == TYPE_DICTIONARY and str(fsh.get("asset", "")) == aid:
			out.append(UiText.f("因子 %s", [str(f.get("id", ""))]))
	return out


func _rebuild_svg_mgr_rows() -> void:
	if svg_mgr_rows == null:
		return
	_clear_children(svg_mgr_rows)
	var head := Label.new()
	head.text = UiText.f("%s.svgassets.json（共 %d 项；新建/复制/删除立即写盘；地图上的锚编辑仍用「保存层编辑」）",
			[current_world_id if not current_world_id.is_empty() else UiText.t("（未选世界）"),
			_svg_list().size()])
	head.modulate = Color(0.75, 0.8, 0.88)
	head.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	svg_mgr_rows.add_child(head)
	var arr := _svg_list()
	for i in arr.size():
		var a: Dictionary = arr[i] if typeof(arr[i]) == TYPE_DICTIONARY else {}
		if a.is_empty():
			continue
		svg_mgr_rows.add_child(_make_svg_mgr_row(i, a))
	if arr.is_empty():
		var empty := Label.new()
		empty.text = UiText.t("（还没有 SVG 资产——选空间后点「＋新建」）")
		empty.modulate = Color(0.72, 0.78, 0.88)
		svg_mgr_rows.add_child(empty)


func _make_svg_mgr_row(idx: int, a: Dictionary) -> HBoxContainer:
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	box.mouse_filter = Control.MOUSE_FILTER_STOP  # 行接收单击（选中）/双击（直达编辑）
	var aid := str(a.get("id", ""))
	# 缩略图（D6：行内自绘小预览）
	var thumb := Control.new()
	thumb.custom_minimum_size = Vector2(64, 40)
	thumb.draw.connect(func() -> void: _svg_lib_draw_thumb(thumb, a))
	box.add_child(thumb)
	var id_lab := Label.new()
	id_lab.text = aid
	id_lab.tooltip_text = aid
	id_lab.custom_minimum_size = Vector2(80, 0)
	box.add_child(id_lab)
	var sp_lab := Label.new()
	sp_lab.text = _svg_space_label(_asset_space(a))
	sp_lab.custom_minimum_size = Vector2(150, 0)
	box.add_child(sp_lab)
	var n_pts: int = WeatherEngine._parse_anchors(str(a.get("d", "")))["anchors"].size()
	var info := Label.new()
	var users := _svg_usage(aid)
	info.text = UiText.f("%d 锚 · %d 处使用", [n_pts, users.size()])
	info.tooltip_text = "、".join(PackedStringArray(users)) if not users.is_empty() \
			else UiText.t("（无使用者）")
	info.modulate = Color(0.72, 0.78, 0.88) if users.is_empty() else Color(0.9, 0.85, 0.6)
	info.custom_minimum_size = Vector2(120, 0)
	box.add_child(info)
	if idx == _lib_sel:
		box.modulate = Color(1.15, 1.1, 0.9)
	box.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and (ev as InputEventMouseButton).pressed \
				and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			if (ev as InputEventMouseButton).double_click:
				_svg_mgr_edit(idx)
			else:
				_lib_sel = idx
				_rebuild_svg_mgr_rows())
	var edit_btn := Button.new()
	edit_btn.text = UiText.t("编辑")
	edit_btn.pressed.connect(func() -> void: _svg_mgr_edit(idx))
	box.add_child(edit_btn)
	var copy_btn := Button.new()
	copy_btn.text = UiText.t("复制")
	copy_btn.tooltip_text = UiText.t("复制几何与空间为新素材（id 防重号；绑定关系不跟随）")
	copy_btn.pressed.connect(func() -> void: _svg_mgr_duplicate(idx))
	box.add_child(copy_btn)
	var ffv_btn := Button.new()
	ffv_btn.text = UiText.t("导出 FFV")
	ffv_btn.tooltip_text = UiText.t("导出为 SVG（ffv 命名空间；素材无标注，durs/devs 留空）")
	ffv_btn.pressed.connect(func() -> void:
		_lib_ffv_idx = idx
		_lib_ffv_dialog.current_file = aid + ".svg"
		_lib_ffv_dialog.popup_centered(Vector2i(820, 560)))
	box.add_child(ffv_btn)
	var del_btn := Button.new()
	del_btn.text = UiText.t("删除")
	del_btn.pressed.connect(func() -> void: _svg_mgr_delete(idx))
	box.add_child(del_btn)
	return box


## 缩略图：8 采样画形（与引擎同口径），等比缩放进预览框。
func _svg_lib_draw_thumb(cv: Control, a: Dictionary) -> void:
	var sz := cv.size
	if sz.x < 8.0 or sz.y < 8.0:
		return
	var parsed: Dictionary = WeatherEngine._parse_path_pts(str(a.get("d", "")))
	var pts: PackedVector2Array = parsed["pts"]
	if pts.size() < 2:
		cv.draw_rect(Rect2(Vector2.ZERO, sz), Color(1, 1, 1, 0.06))
		return
	var lo := pts[0]
	var hi := pts[0]
	for q in pts:
		lo = lo.min(q)
		hi = hi.max(q)
	var ext := (hi - lo).max(Vector2(1e-6, 1e-6))
	var pad := 4.0
	var sc: float = minf((sz.x - pad * 2.0) / ext.x, (sz.y - pad * 2.0) / ext.y)
	var off := (sz - ext * sc) * 0.5 - lo * sc
	var poly := PackedVector2Array()
	for q in pts:
		poly.append(q * sc + off)
	if bool(parsed["closed"]) and poly.size() >= 3:
		var ring := PackedVector2Array(poly)
		ring.append(poly[0])
		cv.draw_polyline(ring, Color(0.55, 0.9, 0.75), 1.4)
	else:
		cv.draw_polyline(poly, Color(0.55, 0.9, 0.75), 1.4)


## 绑定选中素材（批复「选择相应素材做相关操作」）；空间不符拒绝（防静默误用）。
func _svg_lib_bind(target: String) -> void:
	var arr := _svg_list()
	if _lib_sel < 0 or _lib_sel >= arr.size():
		_set_status(UiText.t("先单击选中一个素材，再点绑定"))
		return
	var a: Dictionary = arr[_lib_sel]
	var aid := str(a.get("id", ""))
	var sp := _asset_space(a)
	var want := "route" if target == "route" else ("deg" if target == "factor" else "km")
	if sp != want:
		_set_status(UiText.f("「%s」是 %s 空间素材，不能绑定到该目标（需要 %s）",
				[aid, sp, want]))
		return
	if target == "route":
		var route := _map_sel_route_dict()
		if route.is_empty():
			_set_status(UiText.t("先在地图页·现象层选中一条路线（路线几何下拉）"))
			return
		route["asset"] = aid
		_refresh_map_layers()
		_set_status(UiText.f("已把 %s 绑定为当前路线的几何（「保存层编辑」落盘）", [aid]))
	elif target == "factor":
		var f := _map_sel_factor()
		if f.is_empty():
			_set_status(UiText.t("先在地图页·因子层选中一个因子"))
			return
		if typeof(f.get("shape")) != TYPE_DICTIONARY:
			f["shape"] = {}
		f["shape"]["asset"] = aid
		_refresh_map_layers()
		_set_status(UiText.f("已把 %s 绑定为当前因子的几何（「保存层编辑」落盘）", [aid]))
	else:
		var e := _current_phen()
		if e.is_empty():
			_set_status(UiText.t("先在「现象」页选中现象"))
			return
		if typeof(e.get("shape")) != TYPE_DICTIONARY:
			e["shape"] = {}
		e["shape"]["type"] = "svg"
		e["shape"]["asset"] = aid
		_set_status(UiText.f("已把 %s 绑定为现象「%s」的覆盖形状（km 空间，记得保存现象）", [aid, str(e.get("id", ""))]))


## 复制（D3 批复）：几何与空间一致、id 防重号；绑定关系不跟随。
func _svg_mgr_duplicate(idx: int) -> void:
	var arr := _svg_list()
	if idx < 0 or idx >= arr.size():
		return
	var src: Dictionary = arr[idx]
	var nid := _svg_next_id(arr)
	arr.append({"id": nid, "space": _asset_space(src), "d": str(src.get("d", ""))})
	SettingsStore.save_svg_assets(current_world_id, svg_doc)
	_lib_sel = arr.size() - 1
	_refresh_map_layers()
	_rebuild_svg_mgr_rows()
	_set_status(UiText.f("已复制 %s → %s（几何与空间相同；绑定关系不跟随）",
			[str(src.get("id", "")), nid]))


## 素材导出 FFV（D3 批复）：单素材单 path；素材不带标注 → durs/devs 留空。
func _svg_lib_ffv_export(path: String) -> void:
	var arr := _svg_list()
	if _lib_ffv_idx < 0 or _lib_ffv_idx >= arr.size():
		return
	var a: Dictionary = arr[_lib_ffv_idx]
	var svg: String = FfvRoutes.export_svg([{"d": str(a.get("d", "")), "weight": 1.0}])
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_set_status(UiText.f("写入失败：%s", [path]))
		return
	f.store_string(svg)
	f.close()
	_set_status(UiText.f("已导出素材 %s → %s", [str(a.get("id", "")), path]))


## 新建 SVG 资产核心（即建即写盘——SVG 是独立文件级资源）；地图层与素材库共用。
func _svg_create_with(space: String) -> String:
	if current_world_id.is_empty():
		_set_status(UiText.t("先在「世界」页选择世界，才能新建 SVG 资产"))
		return ""
	var arr := _svg_list()
	if typeof(svg_doc.get("assets")) != TYPE_ARRAY:
		svg_doc["assets"] = arr
	var nid := _svg_next_id(arr)
	arr.append({"id": nid, "space": space, "d": ""})  # 批Z：空图起笔——首点由画布第一击创建
	SettingsStore.save_svg_assets(current_world_id, svg_doc)
	_map_msvg = arr.size() - 1
	_refresh_map_layers()
	_rebuild_svg_mgr_rows()
	return nid


## 素材库「＋新建」：用素材库的空间下拉。
func _svg_mgr_create() -> void:
	var space := "route"
	if svg_mgr_space_pick.item_count > 0 and svg_mgr_space_pick.selected >= 0:
		space = str(svg_mgr_space_pick.get_item_metadata(svg_mgr_space_pick.selected))
	var nid := _svg_create_with(space)
	if nid.is_empty():
		return
	_set_status(UiText.f("已新建并写盘 %s（空间 %s）——双击素材或点「编辑」到地图绘制", [nid, space]))


## 打开编辑 = 选中到地图（SVG 直接在地图中编辑，批复口径）。
func _svg_mgr_edit(idx: int) -> void:
	var arr := _svg_list()
	if idx < 0 or idx >= arr.size():
		return
	if not _map_layer_svg:
		map_svg_layer_check.set_pressed(true)
	_map_msvg = idx
	_refresh_map_layers()
	_set_status(UiText.f("已选中 %s——切「钢笔」工具单击/拖动画锚，或选择模式拖锚/柄编辑；改完点「保存层编辑」",
			[str((arr[idx] as Dictionary).get("id", ""))]))


func _svg_mgr_delete(idx: int) -> void:
	var arr := _svg_list()
	if idx < 0 or idx >= arr.size():
		return
	var aid := str((arr[idx] as Dictionary).get("id", ""))
	var users := _svg_usage(aid)
	if not users.is_empty():
		_set_status(UiText.f("「%s」仍被使用，先解除分配再删除：%s",
				[aid, "、".join(PackedStringArray(users))]))
		return
	arr.remove_at(idx)
	if _map_msvg == idx:
		_map_msvg = -1
	SettingsStore.save_svg_assets(current_world_id, svg_doc)
	_refresh_map_layers()
	_rebuild_svg_mgr_rows()
	_set_status(UiText.f("已删除 %s（立即写盘）", [aid]))


func _svg_draw_ll(v: Vector2, space: String, rect: Rect2, cfg: Dictionary, anchor: Vector2) -> Vector2:
	# 资产顶点 → 屏幕像素；km 空间锚在视图中心经纬
	if space == "route":
		var ll := _route_norm_to_ll(v, cfg)
		return _ll_px(ll.x, ll.y, rect, cfg)
	if space == "km":
		var lat := anchor.x + v.y / 110.57
		var lon := anchor.y + v.x / (111.32 * cos(deg_to_rad(clampf(lat, -89.0, 89.0))))
		return _ll_px(lat, lon, rect, cfg)
	return _ll_px(v.y, v.x, rect, cfg)  # deg：(x=经度, y=纬度)


func _draw_svg_assets_layer(rect: Rect2, cfg: Dictionary, font: Font) -> void:
	var anchor := MapProjection.from_uv(_px_to_uv(map_view.size * 0.5, rect), cfg)
	var arr := _svg_list()
	for si in arr.size():
		var a: Dictionary = arr[si] if typeof(arr[si]) == TYPE_DICTIONARY else {}
		var space := str(a.get("space", "route"))
		var parsed: Dictionary = WeatherEngine._parse_path_pts(str(a.get("d", "")))
		var pts: PackedVector2Array = parsed["pts"]
		if pts.is_empty():
			continue
		var sel := si == _map_msvg
		var col := Color(0.55, 0.9, 0.75, 0.95) if sel else Color(0.55, 0.9, 0.75, 0.35)
		var poly := PackedVector2Array()
		for q in pts:
			poly.append(_svg_draw_ll(q, space, rect, cfg, anchor))
		if bool(parsed["closed"]) and poly.size() >= 3:
			map_view.draw_colored_polygon(poly, Color(col, 0.12))
			var ring := PackedVector2Array(poly)
			ring.append(poly[0])
			map_view.draw_polyline(ring, col, 2.0 if sel else 1.2)
		else:
			for k in range(1, poly.size()):
				if poly[k - 1].distance_to(poly[k]) < rect.size.x * 0.6:
					map_view.draw_line(poly[k - 1], poly[k], col, 2.0 if sel else 1.2)
		if sel:
			var verts: PackedVector2Array = WeatherEngine._parse_route_verts(str(a.get("d", "")))["verts"]
			for k in verts.size():
				var pos := _svg_draw_ll(verts[k], space, rect, cfg, anchor)
				if _map_drag_node == "snode:%d" % k:
					pos = _svg_draw_ll(_svg_drag_pt, space, rect, cfg, anchor)
				map_view.draw_circle(pos, 6.0, MAP_HANDLE)
				map_view.draw_arc(pos, 6.0, 0, TAU, 20, Color(0, 0, 0, 0.7), 1.5)
			_draw_map_label(font, poly[0] + Vector2(8, -6), "%s(%s)" % [str(a.get("id", "")), space], col)
			if space == "route" and not poly.is_empty():
				# 批Y：route 空间资产同样标起点
				map_view.draw_rect(Rect2(poly[0] - Vector2(8, 8), Vector2(16, 16)),
						Color(0.98, 0.95, 0.75), true)
				map_view.draw_rect(Rect2(poly[0] - Vector2(8, 8), Vector2(16, 16)),
						Color(0, 0, 0, 0.85), false, 1.5)
				_draw_map_label(font, poly[0] + Vector2(11, -16), UiText.t("起"), Color(1, 0.95, 0.6))


func _map_hit_svg_node(pos: Vector2, rect: Rect2) -> String:
	var a := _map_sel_asset()
	if a.is_empty():
		return ""
	var cfg := _map_cfg()
	var anchor := MapProjection.from_uv(_px_to_uv(map_view.size * 0.5, rect), cfg)
	var space := _asset_space(a)
	var verts: PackedVector2Array = WeatherEngine._parse_route_verts(str(a.get("d", "")))["verts"]
	for k in verts.size():
		if _svg_draw_ll(verts[k], space, rect, cfg, anchor).distance_to(pos) <= 9.0:
			return "snode:%d" % k
	return ""


func _svg_uv_to_val(uv: Vector2, space: String, anchor: Vector2) -> Vector2:
	var cfg := _map_cfg()
	if space == "route":
		var ll := MapProjection.from_uv(uv, cfg)
		var lat_top := float(cfg.get("lat_top", 90.0))
		var lat_bot := float(cfg.get("lat_bottom", -90.0))
		return Vector2(clampf(uv.x, 0.0, 1.0),
				clampf((lat_top - ll.x) / maxf(0.0001, lat_top - lat_bot), 0.0, 1.0))
	var ll2 := MapProjection.from_uv(uv, cfg)
	if space == "km":
		return Vector2((ll2.y - anchor.y) * 111.32 * cos(deg_to_rad(clampf(ll2.x, -89.0, 89.0))),
				(ll2.x - anchor.x) * 110.57)
	return Vector2(ll2.y, ll2.x)  # deg (经度, 纬度)


## 资产顶点行（复用路线行机械；km 空间行显示东/北 km）
func _make_svg_vertex_row(a: Dictionary, verts: PackedVector2Array, k: int) -> HBoxContainer:
	var box := HBoxContainer.new()
	var lab := Label.new()
	lab.text = "v%d" % k
	lab.custom_minimum_size = Vector2(36, 0)
	box.add_child(lab)
	var space := _asset_space(a)
	if space == "km":
		var ek := Label.new()
		ek.text = UiText.t("东km")
		box.add_child(ek)
		var es := SpinBox.new()
		es.min_value = -20000.0
		es.max_value = 20000.0
		es.step = 1.0
		es.value = verts[k].x
		var nk := Label.new()
		nk.text = UiText.t("北km")
		box.add_child(nk)
		var ns := SpinBox.new()
		ns.min_value = -20000.0
		ns.max_value = 20000.0
		ns.step = 1.0
		ns.value = verts[k].y
		var tg: Dictionary = {"kind": "svg", "obj": a, "route": {}}
		var write := func(_v: float) -> void:
			var anch: Array = _parse_anchors(_geo_d(tg))["anchors"]
			if k >= anch.size():
				return
			anch[k]["pos"] = Vector2(es.value, ns.value)
			_geo_set_d(tg, _d_from_anchors(anch, _geo_closed(tg), _geo_fmt(tg)))
			map_view.queue_redraw()
		es.value_changed.connect(write)
		ns.value_changed.connect(write)
		box.add_child(es)
		box.add_child(ns)
	else:
		var pos_lab := Label.new()
		pos_lab.text = "%.3f, %.3f" % [verts[k].x, verts[k].y]
		pos_lab.custom_minimum_size = Vector2(110, 0)
		pos_lab.modulate = Color(0.7, 0.76, 0.86)
		box.add_child(pos_lab)
	_geo_row_buttons(box, {"kind": "svg", "obj": a, "route": {}}, k)
	return box



func _map_hit_phen_node(pos: Vector2, rect: Rect2) -> String:
	var cfg := _map_cfg()
	var routes := _map_sel_routes()
	for ri in routes.size():
		var route: Dictionary = routes[ri]
		var geo: Dictionary = _route_geo_target(route)
		var verts: PackedVector2Array = WeatherEngine._parse_route_verts(str(geo.get("d", "")))["verts"]
		for k in verts.size():
			var ll := _route_norm_to_ll(verts[k], cfg)
			if _ll_px(ll.x, ll.y, rect, cfg).distance_to(pos) <= 9.0:
				return "pnode:%d:%d" % [ri, k]
	return ""


func _map_hit_fac_node(pos: Vector2, rect: Rect2) -> String:
	var cfg := _map_cfg()
	var f := _map_sel_factor()
	if f.is_empty():
		return ""
	var sh: Dictionary = f.get("shape", {}) if typeof(f.get("shape")) == TYPE_DICTIONARY else {}
	var verts: PackedVector2Array = WeatherEngine._parse_route_verts(str(sh.get("path", "")))["verts"]
	for k in verts.size():
		if _ll_px(verts[k].y, verts[k].x, rect, cfg).distance_to(pos) <= 9.0:
			return "fnode:%d" % k
	return ""


## 拖拽落定：节点位置写回路线 d / 因子 path。
func _map_node_writeback(node: String) -> void:
	if node.begins_with("pnode:"):
		var pp := node.substr(6).split(":")
		var ri := int(pp[0])
		var vi := int(pp[1])
		var routes := _map_sel_routes()
		if ri < 0 or ri >= routes.size():
			return
		var route: Dictionary = routes[ri]
		var geo: Dictionary = _route_geo_target(route)
		var tg: Dictionary = {"kind": "phen", "obj": geo, "route": route}
		var anch: Array = _parse_anchors(_geo_d(tg))["anchors"]
		if vi < 0 or vi >= anch.size():
			return
		anch[vi]["pos"] = _map_drag_pt  # 锚模型写回：曲线柄随锚平移（批U）
		_geo_set_d(tg, _d_from_anchors(anch, _geo_closed(tg), _geo_fmt(tg)))
		_refresh_map_layers()
		var via := "（经资产 %s）" % str(geo.get("id", "")) if geo != route else ""
		_set_status(UiText.f("路线 %d 锚 %d 已移动%s（记得保存）", [ri, vi, via]))
	elif node.begins_with("snode:"):
		var vi3 := int(node.substr(6))
		var a := _map_sel_asset()
		if a.is_empty():
			return
		var tg: Dictionary = {"kind": "svg", "obj": a, "route": {}}
		var anch: Array = _parse_anchors(_geo_d(tg))["anchors"]
		if vi3 < 0 or vi3 >= anch.size():
			return
		anch[vi3]["pos"] = _svg_drag_pt  # 锚模型写回：曲线柄随锚平移（批U）
		_geo_set_d(tg, _d_from_anchors(anch, _geo_closed(tg), _geo_fmt(tg)))
		_refresh_map_layers()
		_set_status(UiText.f("SVG 资产锚 %d 已移动（记得保存）", [vi3]))
	elif node.begins_with("fnode:"):
		var vi2 := int(node.substr(6))
		var f := _map_sel_factor()
		if f.is_empty():
			return
		var tf: Dictionary = {"kind": "fac", "obj": f, "route": {}}
		var anchf: Array = _parse_anchors(_geo_d(tf))["anchors"]
		if vi2 < 0 or vi2 >= anchf.size():
			return
		anchf[vi2]["pos"] = _map_drag_pt
		_geo_set_d(tf, _d_from_anchors(anchf, _geo_closed(tf), _geo_fmt(tf)))
		_refresh_map_layers()
		_set_status(UiText.f("因子几何锚 %d 已移动（记得保存）", [vi2]))


func _refresh_map_layers() -> void:
	var ok := _ed_map_phen_ok()
	map_phen_layer_check.disabled = not ok
	map_fac_layer_check.disabled = not ok
	map_tool_pick.disabled = not ok
	var have_world := not current_world_id.is_empty()
	map_obj_add_btn.disabled = not have_world
	map_obj_mod_btn.disabled = not have_world
	map_obj_del_btn.disabled = not have_world
	map_save_layer_btn.disabled = not ok
	var was := _map_syncing
	_map_syncing = true
	map_phen_pick.clear()
	if ok:
		var arr := _phen_list()
		for i2 in arr.size():
			var ev2: Dictionary = arr[i2] if typeof(arr[i2]) == TYPE_DICTIONARY else {}
			var eid := str(ev2.get("id", ""))
			map_phen_pick.add_item(eid if not eid.is_empty() else UiText.t("（未命名）"), 0)
			map_phen_pick.set_item_metadata(i2, i2)
		if arr.is_empty():
			map_phen_pick.add_item(UiText.t("（该世界暂无现象——先到「现象」页创建）"), 0)
			map_phen_pick.set_item_disabled(0, true)
		if _map_mphen < 0 or _map_mphen >= arr.size():
			_map_mphen = phen_index if (phen_index >= 0 and phen_index < arr.size()) 					else (0 if not arr.is_empty() else -1)
		if _map_mphen >= 0:
			map_phen_pick.select(_map_mphen)
	else:
		map_phen_pick.add_item(UiText.t("（需与「现象」页同一世界）"), 0)
		map_phen_pick.set_item_disabled(0, true)
	map_route_pick.clear()
	var routes := _map_sel_routes()
	for ri in routes.size():
		var rv: Variant = routes[ri]
		if typeof(rv) != TYPE_DICTIONARY:
			continue
		var r: Dictionary = rv
		var ann: Array = r.get("ann", []) if typeof(r.get("ann")) == TYPE_ARRAY else []
		var tot := 0.0
		for k in ann.size() - 1:
			if typeof(ann[k]) == TYPE_DICTIONARY:
				tot += float(ann[k].get("dur", 0.0))
		map_route_pick.add_item(UiText.f("路线%d（权重 %.1f / 标注 %.0f 小时）",
				[ri, float(r.get("weight", 1.0)), tot]), 0)
		map_route_pick.set_item_metadata(ri, ri)
	if routes.is_empty():
		map_route_pick.add_item(UiText.t("（无路线——点「＋路线」后用钢笔画）"), 0)
		map_route_pick.set_item_disabled(0, true)
	elif _map_mroute < 0 or _map_mroute >= routes.size():
		_map_mroute = 0
	if _map_mroute >= 0 and not routes.is_empty():
		map_route_pick.select(_map_mroute)
	map_fac_pick.clear()
	var fs := _gf_list()
	for fi in fs.size():
		var fv: Dictionary = fs[fi] if typeof(fs[fi]) == TYPE_DICTIONARY else {}
		map_fac_pick.add_item("%s·%s" % [str(fv.get("id", "")), str(fv.get("kind", ""))], 0)
		map_fac_pick.set_item_metadata(fi, fi)
	if fs.is_empty():
		map_fac_pick.add_item(UiText.t("（无地理因子——到「现象」页添加）"), 0)
		map_fac_pick.set_item_disabled(0, true)
	elif _map_mfac < 0 or _map_mfac >= fs.size():
		_map_mfac = 0
	if _map_mfac >= 0 and not fs.is_empty():
		map_fac_pick.select(_map_mfac)
	# SVG 空间下拉 + 资产下拉（批T 实锤：两者从未被填充过——空间永远空、资产永远选不回，
	# 「绘制 SVG 连第一步都做不到」的直接原因）
	if map_svg_space_pick.item_count == 0:
		for sp in SVG_SPACES:
			map_svg_space_pick.add_item(UiText.t(str(sp[1])), 0)
			map_svg_space_pick.set_item_metadata(map_svg_space_pick.item_count - 1, str(sp[0]))
		map_svg_space_pick.select(0)
	map_svg_pick.clear()
	var svs := _svg_list()
	for sv_i in svs.size():
		var sv: Dictionary = svs[sv_i] if typeof(svs[sv_i]) == TYPE_DICTIONARY else {}
		if sv.is_empty():
			continue
		var sp2 := _asset_space(sv)
		var sp_name := str(sv.get("id", ""))
		for pair in SVG_SPACES:
			if str(pair[0]) == sp2:
				sp_name = UiText.f("%s（%s）", [str(sv.get("id", "")), UiText.t(str(pair[1]))])
				break
		map_svg_pick.add_item(sp_name, 0)
		map_svg_pick.set_item_metadata(sv_i, sv_i)
	if svs.is_empty():
		map_svg_pick.add_item(UiText.t("（无资产——点「＋资产」新建）"), 0)
		map_svg_pick.set_item_disabled(0, true)
	else:
		if _map_msvg < 0 or _map_msvg >= svs.size():
			_map_msvg = 0
		map_svg_pick.select(_map_msvg)
	# 批U：目标/锚数变化后钳掉失效的选中锚
	if _geo_sel >= 0:
		var tc := _geo_target()
		var na: int = (_parse_anchors(_geo_d(tc))["anchors"] as Array).size() if not tc.is_empty() else 0
		if _geo_sel >= na:
			_geo_sel = -1
	_geo_float_refresh()  # 批V：浮窗随选中/目标变化
	_map_syncing = was
	_rebuild_map_node_rows()
	_update_map_layer_hint()
	map_view.queue_redraw()


func _update_map_layer_hint() -> void:
	if not _ed_map_phen_ok():
		map_layer_hint.text = UiText.t("现象层/因子层编辑的是「现象页」当前世界的数据——请把两页选到同一个世界")
		return
	if _map_layer_phen and _map_layer_fac:
		map_layer_hint.text = UiText.t("选择模式：拖锚/柄编辑、双击锚平滑↔转角；钢笔模式：单击/拖动画锚；下方行改时长/偏差")
	elif _map_layer_phen:
		map_layer_hint.text = UiText.t("现象层：选择模式拖锚编辑；切「钢笔」后单击/拖动续画；时长/偏差权重在下方行里改")
	elif _map_layer_fac:
		map_layer_hint.text = UiText.t("因子层：拖动几何顶点改形状（闭合=区域，开放=线条）；线条触发=实体路径穿过")
	else:
		map_layer_hint.text = UiText.t("勾选「现象层」或「因子层」开始编辑")


func _rebuild_map_node_rows() -> void:
	_clear_children(map_node_rows)
	if not _ed_map_phen_ok():
		return
	if _map_layer_phen:
		var route := _map_sel_route_dict()
		if not route.is_empty():
			var brow := HBoxContainer.new()
			var blab := Label.new()
			blab.text = UiText.t("路线几何（SVG 资产分配）")
			brow.add_child(blab)
			var bpick := OptionButton.new()
			var aid := str(route.get("asset", ""))
			bpick.add_item(UiText.t("（内联）"), 0)
			bpick.set_item_metadata(0, "")
			var ri2 := 1
			for a in _svg_list():
				if typeof(a) != TYPE_DICTIONARY or str(a.get("space", "")) != "route":
					continue
				bpick.add_item(str(a.get("id", "")), 0)
				bpick.set_item_metadata(ri2, str(a.get("id", "")))
				if str(a.get("id", "")) == aid:
					bpick.select(ri2)
				ri2 += 1
			if aid.is_empty():
				bpick.select(0)
			bpick.item_selected.connect(func(idx: int) -> void:
				var picked := str(bpick.get_item_metadata(idx))
				if picked.is_empty():
					route.erase("asset")
				else:
					route["asset"] = picked
				_refresh_map_layers())
			brow.add_child(bpick)
			map_node_rows.add_child(brow)
			var wrow := HBoxContainer.new()
			var wlab := Label.new()
			wlab.text = UiText.t("路线权重（多路径加权标号）")
			wrow.add_child(wlab)
			var wspin := SpinBox.new()
			wspin.min_value = 0.0
			wspin.max_value = 1000.0
			wspin.step = 0.1
			wspin.value = float(route.get("weight", 1.0))
			wspin.value_changed.connect(func(v: float) -> void: route["weight"] = v)
			wrow.add_child(wspin)
			map_node_rows.add_child(wrow)
			var verts: PackedVector2Array = WeatherEngine._parse_route_verts(str(route.get("d", "")))["verts"]
			var ann_v: Variant = route.get("ann")
			var ann: Array = ann_v if typeof(ann_v) == TYPE_ARRAY else []
			for k in verts.size():
				map_node_rows.add_child(_make_route_vertex_row(route, verts, ann, k))
	if _map_layer_svg:
		var a := _map_sel_asset()
		if not a.is_empty():
			var idrow := HBoxContainer.new()
			var idlab := Label.new()
			idlab.text = UiText.t("资产 id（因子/运动/形状按此分配）")
			idrow.add_child(idlab)
			var idedit := LineEdit.new()
			idedit.text = str(a.get("id", ""))
			idedit.text_changed.connect(func(tx: String) -> void: a["id"] = tx.strip_edges())
			idrow.add_child(idedit)
			var spacerow := Label.new()
			spacerow.text = UiText.t("锚编辑：选择模式拖锚/柄，或切「钢笔」画锚；空间=%s" % _asset_space(a))
			map_node_rows.add_child(idrow)
			map_node_rows.add_child(spacerow)
			var sverts: PackedVector2Array = WeatherEngine._parse_route_verts(str(a.get("d", "")))["verts"]
			for k in sverts.size():
				map_node_rows.add_child(_make_svg_vertex_row(a, sverts, k))
	if _map_layer_fac:
		var f := _map_sel_factor()
		if not f.is_empty():
			var sh: Dictionary = f.get("shape", {}) if typeof(f.get("shape")) == TYPE_DICTIONARY else {}
			var srow := HBoxContainer.new()
			var slab := Label.new()
			slab.text = UiText.t("线条触发半宽 stroke（度）")
			srow.add_child(slab)
			var sspin := SpinBox.new()
			sspin.min_value = 0.0
			sspin.max_value = 30.0
			sspin.step = 0.1
			sspin.value = float(sh.get("stroke_deg", 1.0))
			sspin.value_changed.connect(func(v: float) -> void:
				if typeof(f.get("shape")) != TYPE_DICTIONARY:
					f["shape"] = {}
				f["shape"]["stroke_deg"] = v
				map_view.queue_redraw())
			srow.add_child(sspin)
			map_node_rows.add_child(srow)
			var verts2: PackedVector2Array = WeatherEngine._parse_route_verts(str(sh.get("path", "")))["verts"]
			for k in verts2.size():
				map_node_rows.add_child(_make_fac_vertex_row(f, k))


func _make_route_vertex_row(route: Dictionary, verts: PackedVector2Array, ann: Array, k: int) -> HBoxContainer:
	var box := HBoxContainer.new()
	var lab := Label.new()
	lab.text = "v%d" % k
	lab.custom_minimum_size = Vector2(36, 0)
	box.add_child(lab)
	var pos_lab := Label.new()
	pos_lab.text = "%.3f, %.3f" % [verts[k].x, verts[k].y]
	pos_lab.custom_minimum_size = Vector2(104, 0)
	pos_lab.modulate = Color(0.7, 0.76, 0.86)
	box.add_child(pos_lab)
	var a: Dictionary = ann[k] if k < ann.size() and typeof(ann[k]) == TYPE_DICTIONARY else {}
	var dl := Label.new()
	dl.text = UiText.t("到下一点(h)")
	box.add_child(dl)
	var dspin := SpinBox.new()
	dspin.min_value = 0.0
	dspin.max_value = 100000.0
	dspin.step = 1.0
	dspin.custom_minimum_size = Vector2(96, 0)
	dspin.value = float(a.get("dur", 0.0))
	dspin.value_changed.connect(func(v: float) -> void:
		var ann2: Array = route.get("ann", []) if typeof(route.get("ann")) == TYPE_ARRAY else []
		if k < ann2.size():
			ann2[k]["dur"] = int(round(v))
			map_view.queue_redraw())
	box.add_child(dspin)
	var wl := Label.new()
	wl.text = UiText.t("偏差km")
	box.add_child(wl)
	var wspin := SpinBox.new()
	wspin.min_value = 0.0
	wspin.max_value = 5000.0
	wspin.step = 1.0
	wspin.custom_minimum_size = Vector2(84, 0)
	wspin.value = float(a.get("w", 0.0))
	wspin.value_changed.connect(func(v: float) -> void:
		var ann2: Array = route.get("ann", []) if typeof(route.get("ann")) == TYPE_ARRAY else []
		if k < ann2.size():
			ann2[k]["w"] = int(round(v)))
	box.add_child(wspin)
	_geo_row_buttons(box, {"kind": "phen", "obj": _route_geo_target(route), "route": route}, k)
	return box


## 锚行通用按钮（批U）：平滑↔转角（D2）+ ✕ 删锚（前后段缝合，曲线柄保留）。
func _geo_row_buttons(box: HBoxContainer, tg: Dictionary, k: int) -> void:
	var sm := Button.new()
	sm.text = UiText.t("平滑")
	sm.tooltip_text = UiText.t("平滑↔转角：有柄=平滑，无柄=转角；画布双击锚同效")
	sm.pressed.connect(func() -> void: _geo_toggle_smooth(tg, k))
	box.add_child(sm)
	var del := Button.new()
	del.text = "✕"
	del.tooltip_text = UiText.t("删除锚（前后段自动缝合）")
	del.pressed.connect(func() -> void: _geo_delete_anchor(tg, k))
	box.add_child(del)


func _make_fac_vertex_row(f: Dictionary, k: int) -> HBoxContainer:
	var box := HBoxContainer.new()
	var sh: Dictionary = f.get("shape", {}) if typeof(f.get("shape")) == TYPE_DICTIONARY else {}
	var verts: PackedVector2Array = WeatherEngine._parse_route_verts(str(sh.get("path", "")))["verts"]
	if k >= verts.size():
		return box
	var lab := Label.new()
	lab.text = "v%d" % k
	lab.custom_minimum_size = Vector2(36, 0)
	box.add_child(lab)
	var lat_lab := Label.new()
	lat_lab.text = UiText.t("纬度")
	box.add_child(lat_lab)
	var lats := SpinBox.new()
	lats.min_value = -90.0
	lats.max_value = 90.0
	lats.step = 0.01
	lats.custom_minimum_size = Vector2(86, 0)
	lats.value = float(verts[k].y)
	var lon_lab := Label.new()
	lon_lab.text = UiText.t("经度")
	box.add_child(lon_lab)
	var lons := SpinBox.new()
	lons.min_value = -180.0
	lons.max_value = 180.0
	lons.step = 0.01
	lons.custom_minimum_size = Vector2(86, 0)
	lons.value = float(verts[k].x)
	var tf: Dictionary = {"kind": "fac", "obj": f, "route": {}}
	var write := func(_v: float) -> void:
		var anch: Array = _parse_anchors(_geo_d(tf))["anchors"]
		if k >= anch.size():
			return
		anch[k]["pos"] = Vector2(lons.value, lats.value)
		_geo_set_d(tf, _d_from_anchors(anch, _geo_closed(tf), _geo_fmt(tf)))
		map_view.queue_redraw()
	lats.value_changed.connect(write)
	lons.value_changed.connect(write)
	box.add_child(lats)
	box.add_child(lons)
	_geo_row_buttons(box, {"kind": "fac", "obj": f, "route": {}}, k)
	return box


func _on_map_phen_layer_toggled(on: bool) -> void:
	if _map_syncing:
		return
	_map_layer_phen = on
	if on and _map_layer_fac:
		_map_layer_fac = false
		map_fac_layer_check.set_pressed_no_signal(false)
	if on and _map_mphen < 0:
		_map_mphen = 0
	_refresh_map_layers()


func _on_map_fac_layer_toggled(on: bool) -> void:
	if _map_syncing:
		return
	_map_layer_fac = on
	if on and _map_layer_phen:
		_map_layer_phen = false
		map_phen_layer_check.set_pressed_no_signal(false)
	_refresh_map_layers()


func _on_map_mphen_picked(idx: int) -> void:
	if _map_syncing:
		return
	_map_mphen = idx
	_map_mroute = -1
	_refresh_map_layers()


func _on_map_mroute_picked(idx: int) -> void:
	if _map_syncing:
		return
	_map_mroute = idx
	var route := _map_sel_route_dict()
	if not route.is_empty():
		var e := _map_phen_entry()
		_route_ann_backfill(route, float(e.get("speed_kmh", 10.0)))
	_refresh_map_layers()


func _on_map_mfac_picked(idx: int) -> void:
	if _map_syncing:
		return
	_map_mfac = idx
	_refresh_map_layers()


func _on_map_route_add() -> void:
	if not _ed_map_phen_ok() or not _map_layer_phen:
		return
	var e := _map_phen_entry()
	if e.is_empty():
		return
	if typeof(e.get("routes")) != TYPE_ARRAY:
		e["routes"] = []
	(e["routes"] as Array).append({"d": "", "weight": 1.0, "ann": []})  # 批Z：空路线——首点由画布第一击创建
	_map_mroute = (e["routes"] as Array).size() - 1
	_refresh_map_layers()
	_set_status(UiText.t("已添加路线：切「钢笔」工具后在地图上单击/拖动画出锚"))


func _on_map_route_del() -> void:
	if not _ed_map_phen_ok() or not _map_layer_phen:
		return
	var routes := _map_sel_routes()
	if _map_mroute < 0 or _map_mroute >= routes.size():
		return
	routes.remove_at(_map_mroute)
	_map_mroute = -1
	_refresh_map_layers()


## 统一对象操作（批U-2 批复：确定层之后直接新建/修改/删除，不再有层专属按钮）。
## 层决定对象：现象层=路线；因子层=因子（世界所属数据，地图只发起）；SVG 层=资产。

func _map_active_layer() -> String:
	if _map_layer_phen and _ed_map_phen_ok():
		return "phen"
	if _map_layer_fac and _ed_map_fac_ok():
		return "fac"
	if _map_layer_svg and _ed_map_fac_ok():
		return "svg"
	return ""


func _switch_tool_pen() -> void:
	map_tool_pick.select(1)
	_map_tool = "pen"
	map_view.queue_redraw()


func _on_map_obj_add() -> void:
	var layer := _map_active_layer()
	match layer:
		"phen":
			if phen_index >= 0 and phen_index < _phen_list().size():
				_map_mphen = phen_index  # 批AA：画在正在编辑的现象上
			_on_map_route_add()
			if _map_mroute >= 0:
				_switch_tool_pen()
		"fac":
			var arr: Array = gfac_data.get("factors", [])
			var fac_n := arr.size() + 1
			var fac_ids := {}
			for f in arr:
				if typeof(f) == TYPE_DICTIONARY:
					fac_ids[str(f.get("id", ""))] = true
			while fac_ids.has("fac%d" % fac_n):
				fac_n += 1
			arr.append({"id": "fac%d" % fac_n, "kind": "buffer",
					"targets": {"ids": [], "groups": []}, "power": {"speed_mul": 0.5},
					"rand": {"mode": "normal", "strength": 0.3},
					"shape": {"path": "", "stroke_deg": 1.0}})
			gfac_data["factors"] = arr
			_map_mfac = arr.size() - 1
			_rebuild_gf_rows()
			_refresh_map_layers()
			_switch_tool_pen()
			_set_status(UiText.t("已新建因子 fac%d（kind 暂为 buffer）：钢笔画几何；力度字典/kind 在「世界」页配" % fac_n))
		"svg":
			var space := "route"
			if map_svg_space_pick.item_count > 0 and map_svg_space_pick.selected >= 0:
				space = str(map_svg_space_pick.get_item_metadata(map_svg_space_pick.selected))
			var nid := _svg_create_with(space)
			if not nid.is_empty():
				_switch_tool_pen()
				_set_status(UiText.f("已新建并写盘 %s（空间 %s）：钢笔单击/拖动画锚", [nid, space]))
		_:
			_set_status(UiText.t("先勾选一个层（现象层/因子层/SVG 资产层）再新建"))


func _on_map_obj_mod() -> void:
	var layer := _map_active_layer()
	match layer:
		"phen":
			var routes := _map_sel_routes()
			if routes.is_empty():
				_set_status(UiText.t("该现象没有路线——先点「新建」"))
				return
			if _map_mroute < 0 or _map_mroute >= routes.size():
				_map_mroute = 0
		"fac":
			var fs := _gf_list()
			if fs.is_empty():
				_set_status(UiText.t("该世界没有因子——先点「新建」"))
				return
			if _map_mfac < 0 or _map_mfac >= fs.size():
				_map_mfac = 0
		"svg":
			var svs := _svg_list()
			if svs.is_empty():
				_set_status(UiText.t("没有 SVG 资产——先点「新建」"))
				return
			if _map_msvg < 0 or _map_msvg >= svs.size():
				_map_msvg = 0
		_:
			_set_status(UiText.t("先勾选一个层（现象层/因子层/SVG 资产层）再修改"))
			return
	_refresh_map_layers()
	_switch_tool_pen()
	_set_status(UiText.t("修改：钢笔单击/拖动调整锚与柄；选择模式拖锚/柄；「保存层编辑」落盘"))


func _on_map_obj_del() -> void:
	var layer := _map_active_layer()
	match layer:
		"phen":
			var routes := _map_sel_routes()
			if routes.is_empty() or _map_mroute < 0 or _map_mroute >= routes.size():
				_set_status(UiText.t("先在下拉框选择要删除的路线"))
				return
			routes.remove_at(_map_mroute)
			_map_mroute = -1
			_refresh_map_layers()
			_set_status(UiText.t("已删除路线（「保存层编辑」落盘）"))
		"fac":
			var fs := _gf_list()
			if _map_mfac < 0 or _map_mfac >= fs.size():
				_set_status(UiText.t("先在下拉框选择要删除的因子"))
				return
			var fid := str((fs[_map_mfac] as Dictionary).get("id", ""))
			fs.remove_at(_map_mfac)
			_map_mfac = -1
			_rebuild_gf_rows()
			_refresh_map_layers()
			SettingsStore.save_phenofactors(current_world_id, gfac_data)
			_set_status(UiText.f("已删除因子 %s（立即写盘；力度字典在「世界」页可复核）", [fid]))
		"svg":
			var svs := _svg_list()
			if _map_msvg < 0 or _map_msvg >= svs.size():
				_set_status(UiText.t("先在下拉框选择要删除的 SVG 资产"))
				return
			_svg_mgr_delete(_map_msvg)  # 使用者门卫 + 立即写盘（素材库同款）
		_:
			_set_status(UiText.t("先勾选一个层（现象层/因子层/SVG 资产层）再删除"))


## 批W：浮窗呼出按钮——无选中时选末锚并弹出。
func _on_map_float_btn() -> void:
	var t := _geo_target()
	var anch: Array = [] if t.is_empty() else _parse_anchors(_geo_d(t))["anchors"]
	if anch.is_empty():
		_set_status(UiText.t("勾选层并选择对象后，浮窗显示其锚"))
		return
	if _geo_sel < 0 or _geo_sel >= anch.size():
		_geo_sel = anch.size() - 1
	_geo_float_refresh()


func _on_map_save_layers() -> void:
	var msg := ""
	if _map_layer_phen:
		if not _ed_map_phen_ok():
			_set_status(UiText.t("现象层需要与「现象」页选中的世界一致"))
			return
		_normalize_phen_doc(phen_data)
		if _save_key("phen:" + phen_world_id):
			_save_zh_names_if_dirty()
			msg += UiText.t("现象已保存；")
	if _map_layer_fac and not current_world_id.is_empty():
		if SettingsStore.save_phenofactors(current_world_id, gfac_data) == OK:
			msg += UiText.t("因子已保存；")
	if _map_layer_svg and not current_world_id.is_empty():
		if SettingsStore.save_svg_assets(current_world_id, svg_doc) == OK:
			msg += UiText.t("SVG 资产已保存；")
	_set_status(msg if not msg.is_empty() else UiText.t("没有启用的图层可保存"))


func _map_hit(pos: Vector2, rect: Rect2) -> String:
	if _map_tool == "pen":
		return ""  # 钢笔模式：画布点击全归钢笔（标定点选在 press 更早处，不受影响）
	var gh := _map_hit_geo_handle(pos, rect)
	if gh != "":
		return gh  # 选中锚的控制柄优先于其它锚
	var view := Rect2(Vector2.ZERO, map_view.size)
	var period := _map_period()
	if _map_layer_phen and _ed_map_phen_ok():
		var hp := _map_hit_phen_node(pos, rect)
		if hp != "":
			return hp
	if _map_layer_fac and _ed_map_fac_ok():
		var hf := _map_hit_fac_node(pos, rect)
		if hf != "":
			return hf
	if _map_layer_svg and _ed_map_fac_ok():
		var hs := _map_hit_svg_node(pos, rect)
		if hs != "":
			return hs
	var gs := _map_hit_geo_seg(pos, rect)
	if gs != "":
		return gs  # 批X：线段命中在所有锚之后——锚体永远优先，线段只接管锚之间的曲线
	# 批W：城市定位勾选框（默认关）——勾选后才可选中/拖动城市，平时点击零误触
	if _map_city_edit:
		for id in _map_cities:
			var uv := _city_uv(str(id))
			if uv.x > -900.0 and _uv_to_px(uv, rect).distance_to(pos) <= MAP_CITY_RADIUS:
				return "city:" + str(id)
	var cfg := _map_cfg()
	# 批V：赤道/0°经线句柄只在「标定」子窗打开时可拖——平时点击地图不再误触标定
	if map_cal_win != null and map_cal_win.visible:
		var pu := MapProjection.to_uv(0.0, 0.0, cfg).x
		if pos.y >= rect.position.y - 4.0 and pos.y <= rect.end.y + 4.0:
			for k in _visible_tiles(rect, view):
				var x := rect.position.x + (pu + float(k) * period) * rect.size.x
				if x >= view.position.x and x <= view.end.x and absf(x - pos.x) <= MAP_HANDLE_RADIUS:
					return "prime"
		var ey := rect.position.y + MapProjection.equator_v(cfg) * rect.size.y
		if ey >= view.position.y and ey <= view.end.y and absf(ey - pos.y) <= MAP_HANDLE_RADIUS:
			return "equator"
	return ""


func _map_zoom_at(pos: Vector2, factor: float) -> void:
	var rect := _map_rect()
	if rect.size == Vector2.ZERO:
		return
	var before := _px_to_uv(pos, rect)
	_map_zoom = clampf(_map_zoom * factor, 1.0, MAP_ZOOM_MAX)
	# 鼠标下的那个图上点不动：pan += 缩放前 − 缩放后（同一像素下的归一化坐标差）
	_set_pan(_map_pan + (before - _px_to_uv(pos, _map_rect())))


func _click_place(uv: Vector2) -> void:
	if map_city_id.is_empty():
		_set_status(UiText.t("请先在地图页选择要定位的城市"))
		return
	_place_city_at(map_city_id, uv)


## 把城市锚定到参考图上的这个位置：写城市 JSON（经纬度由当前地图配置换算）；
## 定点依赖地图配置，所以地图配置有未保存改动时一并落盘（只写 map 字段）。
func _place_city_at(id: String, uv: Vector2) -> void:
	if uv.y < 0.0 or uv.y > 1.0:
		_set_status(UiText.t("请点在参考图的上下缘之间"))
		return
	if not SettingsStore.data_writable():
		_set_status(UiText.f("⚠ 数据目录不可写：%s（改动无法保存）——请把数据移到可写位置，或用 --data-dir=<路径> 指定", [SettingsStore.data_root()]))
		return
	var cfg := _map_cfg()
	var cd := SettingsStore.load_city(id)
	cd["anchor"] = ANCHOR_MAP
	cd["map_x"] = _round4(uv.x)
	cd["map_y"] = _round4(uv.y)
	var ll := MapProjection.from_uv(uv, cfg)
	cd["lati"] = _round2(ll.x)
	cd["long"] = _round2(ll.y)
	var err := SettingsStore.save_city(id, cd)
	if err != OK:
		_set_status(UiText.f("写入失败（%d）", [err]))
		return
	var map_saved := _map_config_dirty()
	_persist_map_config()
	_map_cities[id] = SettingsStore.load_city(id)
	_sync_geo_into_docs(id, cd)
	_update_geo_inputs()
	map_view.queue_redraw()
	var status := UiText.f("已将 %s 定位到图上（换算：纬度 %.2f°、经度 %.2f°）", [id, cd["lati"], cd["long"]])
	if map_saved:
		status += "　·　" + UiText.t("地图配置已一并保存")
	_set_status(status)


func _map_config_dirty() -> bool:
	var snap: Dictionary = _snapshots.get("world:" + current_world_id, {})
	return not (snap.has("map") and JSON.stringify(_map_cfg()) == JSON.stringify(snap["map"]))


# ———————— 导出城市（m3.10 批复：地名 yaml 一并带走，文件层面直接共享）——————

## 把城市打包成可直接分享的文件夹：<目标>/<城市ID>/ 下含
## Climate（气候表）、Cities（城市设置）、Worlds（引用的世界与现象模板、地图图片）、
## Localization（全部语言文件：标准预设 + 自定义/虚构）。
func _on_city_export(dir: String) -> void:
	var id := current_city_id
	if id.is_empty():
		return
	var root_dir := dir.path_join(id)
	var ok := true
	var csv_src := SettingsStore.os_path(SettingsStore.climate_dir()).path_join(id + ".csv")
	ok = _copy_file(csv_src, root_dir.path_join("Climate").path_join(id + ".csv")) and ok
	ok = _copy_file(SettingsStore.os_path(SettingsStore.cities_dir()).path_join(id + ".json"),
			root_dir.path_join("Cities").path_join(id + ".json")) and ok
	var wid := str(current_city.get("world", ""))
	if wid != "" and world_ids.has(wid):
		ok = _copy_file(SettingsStore.os_path(SettingsStore.worlds_dir()).path_join(wid + ".json"),
				root_dir.path_join("Worlds").path_join(wid + ".json")) and ok
		var phen := SettingsStore.phenomena_path(wid)
		if FileAccess.file_exists(phen):
			ok = _copy_file(SettingsStore.os_path(phen),
					root_dir.path_join("Worlds").path_join(wid + ".phenomena.json")) and ok
		var fest_p := SettingsStore.festivals_path(wid)
		if FileAccess.file_exists(fest_p):
			ok = _copy_file(SettingsStore.os_path(fest_p),
					root_dir.path_join("Worlds").path_join(wid + ".festivals.json")) and ok
		var fac_p := SettingsStore.factions_path(wid)
		if FileAccess.file_exists(fac_p):
			ok = _copy_file(SettingsStore.os_path(fac_p),
					root_dir.path_join("Worlds").path_join(wid + ".factions.json")) and ok
		# 数据根 Maps/<世界>/ 的参考图（导入复制的图存的是相对路径，必须一起走）
		var map_dir := SettingsStore.os_path(SettingsStore.maps_dir()).path_join(wid)
		if DirAccess.dir_exists_absolute(map_dir):
			var msrc := DirAccess.open(map_dir)
			if msrc != null:
				for f in msrc.get_files():
					ok = _copy_file(map_dir.path_join(str(f)),
							root_dir.path_join("Maps").path_join(wid).path_join(str(f))) and ok
	# 语言文件全带走：标准预设 + 自定义/虚构语言（对方目录里同名文件由用户自行合并/取舍）
	var loc_src := SettingsStore.os_path(SettingsStore.loc_dir())
	var lsrc := DirAccess.open(loc_src)
	if lsrc != null:
		for f in lsrc.get_files():
			if str(f).ends_with(".yaml") or str(f).ends_with(".json"):
				ok = _copy_file(loc_src.path_join(str(f)),
						root_dir.path_join("Localization").path_join(str(f))) and ok
	if ok:
		_set_status(UiText.f("城市已导出到：%s（含地名 yaml，整个文件夹拷给对方即可）", [root_dir]))
	else:
		_set_status(UiText.f("导出完成但有文件失败，见状态记录：%s", [root_dir]))


# ———————— .ffw 内容包（m3.13 批复）——————

## 当前城市文档 key 对应的数据根相对路径（保存后查覆盖用）。
func _doc_rel(key: String) -> String:
	match _kind(key):
		"world":
			return "Worlds/%s.json" % _id(key)
		"city":
			return "Cities/%s.json" % _id(key)
		"fest":
			return "Worlds/%s.festivals.json" % _id(key)
		"fac":
			return "Worlds/%s.factions.json" % _id(key)
		"phen":
			return "Worlds/%s.phenomena.json" % _id(key)
	return "Localization/%s.yaml" % _id(key)


## 导出选定内容为一个 .ffw 内容包（单文件 = zip，内部目录与数据根同构）：
## 气候表、城市设置、引用的世界（+现象模板）、参考图、以及**只含相关键**的语言文件
## （键级合并的补丁语义：包只带走“这座城市的表达文本”，不背全量翻译）。
func _on_city_export_ffw(path: String) -> void:
	var id := current_city_id
	if id.is_empty():
		return
	if not path.to_lower().ends_with(".ffw"):
		path += ".ffw"
	# 导出前保持磁盘状态与编辑器一致（城市 + zh 名）
	_ensure_loc_group("cities")[id] = name_edit.text
	if not _save_key("city:" + id):
		return
	_save_zh_names_if_dirty()
	var wid := str(current_city.get("world", ""))
	var phen_ids := PackedStringArray()
	var phen := SettingsStore.load_phenomena(wid) if wid != "" else {}
	if typeof(phen.get("phenomena", null)) == TYPE_ARRAY:
		for e in phen["phenomena"]:
			phen_ids.append(str(e.get("id", "")))
	var files := {}  # 内部相对路径 -> PackedByteArray
	var csv := SettingsStore.climate_dir().path_join(id + ".csv")
	if FileAccess.file_exists(csv):
		files["Climate/%s.csv" % id] = _read_bytes(csv)
	files["Cities/%s.json" % id] = _read_bytes(SettingsStore.cities_dir().path_join(id + ".json"))
	if wid != "" and world_ids.has(wid):
		files["Worlds/%s.json" % wid] = _read_bytes(SettingsStore.worlds_dir().path_join(wid + ".json"))
		var phen_p := SettingsStore.phenomena_path(wid)
		if FileAccess.file_exists(phen_p):
			files["Worlds/%s.phenomena.json" % wid] = _read_bytes(phen_p)
		var fest_p := SettingsStore.festivals_path(wid)
		if FileAccess.file_exists(fest_p):
			files["Worlds/%s.festivals.json" % wid] = _read_bytes(fest_p)
		var fac_p := SettingsStore.factions_path(wid)
		if FileAccess.file_exists(fac_p):
			files["Worlds/%s.factions.json" % wid] = _read_bytes(fac_p)
		var map_dir := SettingsStore.maps_dir().path_join(wid)
		var msrc := DirAccess.open(SettingsStore.os_path(map_dir))
		if msrc != null:
			for f in msrc.get_files():
				files["Maps/%s/%s" % [wid, f]] = _read_bytes(map_dir.path_join(str(f)))
	# 节日名（批C）：城市分配到的列表里的节日 id 集合
	var fest_ids := PackedStringArray()
	for e in SettingsStore.festivals_for_city(current_city):
		fest_ids.append(str(e["id"]))
	# 势力名（批D）：所属世界的全部势力 id
	var fac_ids := PackedStringArray()
	if wid != "":
		for fid in SettingsStore.load_world_factions(wid).get("factions", {}).keys():
			fac_ids.append(str(fid))
	# 语言文件：每个语言只带与本次导出内容相关的键（cities/worlds/phenomena/festivals 组）
	var langs := SettingsStore.list_languages()
	for lang in langs:
		var merged := SettingsStore.load_language_merged(lang)
		var out := {}
		for pair: Array in [["cities", id], ["worlds", wid], ["phenomena", ""], ["festivals", ""], ["factions", ""]]:
			var group: String = str(pair[0])
			var keys := PackedStringArray()
			if str(pair[1]) != "":
				keys.append(str(pair[1]))
			elif group == "phenomena":
				keys = phen_ids
			elif group == "festivals":
				keys = fest_ids
			elif group == "factions":
				keys = fac_ids
			var entries: Dictionary = merged.get(group, {})
			var sub := {}
			for k in keys:
				if entries.has(str(k)):
					sub[str(k)] = entries[str(k)]
			if not sub.is_empty():
				out[group] = sub
		if not out.is_empty():
			files["Localization/%s.yaml" % lang] = MiniYaml.dumps(out).to_utf8_buffer()
	if _write_ffw(path, files):
		_set_status(UiText.f("内容包已导出：%s（%d 个文件；放进 data/ffmods/ 即生效，文件名靠后的包优先）", [
			path, files.size()]))


static func _read_bytes(path: String) -> PackedByteArray:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_buffer(f.get_length()) if f != null else PackedByteArray()


## 写 .ffw（zip；内部目录与数据根同构——手动解压进 data/ 也能用）。
static func _write_ffw(path: String, files: Dictionary) -> bool:
	var zp := ZIPPacker.new()
	if zp.open(path) != OK:
		return false
	var names := files.keys()
	names.sort()
	for rel in names:
		zp.start_file(str(rel))
		zp.write_file(files[rel])
		zp.close_file()
	zp.close()
	return true


## 导入内容包：拷进 data/ffmods/（文件名决定优先级），重新加载后生效。
func _on_ffw_import(path: String) -> void:
	DirAccess.make_dir_recursive_absolute(SettingsStore.os_path(FfwPacks.dir()))
	var dst := FfwPacks.dir().path_join(path.get_file())
	if DirAccess.copy_absolute(path, SettingsStore.os_path(dst)) != OK:
		_set_status(UiText.f("内容包导入失败：%s", [path]))
		return
	FfwPacks.invalidate()
	SettingsStore.invalidate_localization_cache()
	_set_status(UiText.f("内容包已导入 → %s（覆盖优先级随文件名；主界面「重新加载气候数据」后生效）", [dst]))


static func _copy_file(src: String, dst: String) -> bool:
	DirAccess.make_dir_recursive_absolute(dst.get_base_dir())
	return DirAccess.copy_absolute(src, dst) == OK


# ———————— 工具 ————————

func _clear_children(node: Node) -> void:
	for c in node.get_children():
		node.remove_child(c)
		c.queue_free()


func _split_list(text: String) -> Array:
	var out := []
	for part in text.split(","):
		var p := part.strip_edges()
		if not p.is_empty():
			out.append(p)
	return out


func _join_list(value: Variant) -> String:
	if typeof(value) != TYPE_ARRAY:
		return str(value) if value != null else ""
	var parts := PackedStringArray()
	for x in value:
		parts.append(str(x))
	return ", ".join(parts)


## 保留两位小数：round(x·100)/100——比按步长取整干净，不会把浮点毛刺写进 JSON。
static func _round2(v: float) -> float:
	var r := roundf(v * 100.0) / 100.0
	return 0.0 if r == 0.0 else r  # 避免写出 "-0.0"


## 图上位置保留四位小数（4096px 宽的图上约 0.4px）。
static func _round4(v: float) -> float:
	var r := roundf(v * 10000.0) / 10000.0
	return 0.0 if r == 0.0 else r


func _set_status(text: String) -> void:
	_status_text = text
	_apply_status()


## 状态栏 = 最近一条状态 + 脏标记（草稿快照机制）+ 数据目录可写性（m3.12 批复）。
func _apply_status() -> void:
	var n := _dirty_keys().size()
	status_label.text = _status_text + ("　" + UiText.f("●　有 %d 处未保存改动（关闭时会询问处理）", [n]) if n > 0 else "")
	if not SettingsStore.data_writable():
		status_label.text += "　" + UiText.f("⚠ 数据目录不可写：%s（改动无法保存）——请把数据移到可写位置，或用 --data-dir=<路径> 指定", [SettingsStore.data_root()])


# ———————— 势力页（批D 前置：世界持定义、势力持分配模板、城市持覆盖）——————

func _refresh_fac_worlds() -> void:
	fac_world_pick.clear()
	for id in world_ids:
		var disp := _zh_name("worlds", id)
		fac_world_pick.add_item(UiText.f(FMT_ID_NAME, [id, disp]) if not disp.is_empty() else id, 0)
		fac_world_pick.set_item_metadata(fac_world_pick.item_count - 1, id)
	if fac_world_id == "" and not world_ids.is_empty():
		fac_world_id = world_ids[0]
	for i in fac_world_pick.item_count:
		if str(fac_world_pick.get_item_metadata(i)) == fac_world_id:
			fac_world_pick.select(i)
			break


func _select_fac_world(id: String) -> void:
	_stash_open("fac:" + fac_world_id, fac_data)
	fac_world_id = id
	fac_faction_id = ""
	var key := "fac:" + id
	if id == "":
		fac_data = {}
	elif _stash.has(key):
		fac_data = _stash[key]
		_stash.erase(key)
	else:
		fac_data = _load_doc(key)
		_snapshot(key, fac_data)
	_refresh_fac_worlds()
	_refresh_fac_factions()


func _refresh_fac_factions() -> void:
	_fac_syncing = true
	fac_pick.clear()
	var factions: Dictionary = fac_data.get("factions", {})
	var ids: Array = factions.keys()
	ids.sort()
	for fid in ids:
		var n: int = (factions[fid].get("cities", []) as Array).size()
		fac_pick.add_item("%s（%d）" % [str(fid), n], 0)
		fac_pick.set_item_metadata(fac_pick.item_count - 1, str(fid))
	if not ids.has(fac_faction_id):
		fac_faction_id = str(ids[0]) if not ids.is_empty() else ""
	for i in fac_pick.item_count:
		if str(fac_pick.get_item_metadata(i)) == fac_faction_id:
			fac_pick.select(i)
			break
	_fac_syncing = false
	_rebuild_fac_form()


func _fac_faction() -> Dictionary:
	if fac_faction_id == "":
		return {}
	var f: Variant = fac_data.get("factions", {}).get(fac_faction_id, {})
	return f if typeof(f) == TYPE_DICTIONARY else {}


func _rebuild_fac_form() -> void:
	_fac_syncing = true
	var f := _fac_faction()
	var has := not f.is_empty()
	fac_id_edit.editable = has
	fac_cal_pick.disabled = not has
	fac_alt_pick.disabled = not has
	fac_apply_btn.disabled = not has
	fac_del_btn.disabled = not has
	_clear_children(fac_fest_boxes)
	_clear_children(fac_city_boxes)
	if has:
		fac_id_edit.text = fac_faction_id
		# 历法基准/副历法：本世界历法（副历法首项「不使用」）
		var base_dates: Array = SettingsStore.calendar_entries(SettingsStore.load_world(fac_world_id))
		_fill_system_pick(fac_cal_pick, base_dates, UiText.t("（未指定 → 公历）"),
				str(f.get("calendar", "")), UiText.t("天"))
		_fill_system_pick(fac_alt_pick, base_dates, UiText.t("（不使用）"),
				str(f.get("calendar_alt", "")), UiText.t("天"))
		# 节日列表勾选
		var lists: Dictionary = SettingsStore.load_world_festivals(fac_world_id).get("lists", {})
		var assigned_fest: Array = f.get("festivals", [])
		for lid in lists.keys():
			var cb := CheckBox.new()
			cb.text = "%s（%d）" % [str(lid), (lists[lid] as Array).size()]
			cb.button_pressed = assigned_fest.has(str(lid))
			cb.toggled.connect(func(pressed: bool) -> void:
				if _fac_syncing:
					return
				var arr: Array = _fac_faction().get("festivals", [])
				if pressed and not arr.has(str(lid)):
					arr.append(str(lid))
				elif not pressed and arr.has(str(lid)):
					arr.erase(str(lid))
				_fac_faction()["festivals"] = arr)
			fac_fest_boxes.add_child(cb)
		# 成员城市勾选（本世界的城市）
		var members: Array = f.get("cities", [])
		for cid in SettingsStore.list_city_ids():
			var cd := SettingsStore.load_city(str(cid))
			if str(cd.get("world", "")) != fac_world_id:
				continue
			var cb2 := CheckBox.new()
			var disp := _zh_name("cities", str(cid))
			cb2.text = UiText.f(FMT_ID_NAME, [str(cid), disp]) if not disp.is_empty() else str(cid)
			cb2.button_pressed = members.has(str(cid))
			cb2.toggled.connect(func(pressed: bool) -> void:
				if _fac_syncing:
					return
				var arr: Array = _fac_faction().get("cities", [])
				if pressed and not arr.has(str(cid)):
					arr.append(str(cid))
				elif not pressed and arr.has(str(cid)):
					arr.erase(str(cid))
				_fac_faction()["cities"] = arr)
			fac_city_boxes.add_child(cb2)
	else:
		fac_id_edit.text = ""
	_fac_syncing = false


func _on_fac_world_picked(index: int) -> void:
	_select_fac_world(str(fac_world_pick.get_item_metadata(index)))


func _on_fac_picked(index: int) -> void:
	if _fac_syncing:
		return
	fac_faction_id = str(fac_pick.get_item_metadata(index))
	_rebuild_fac_form()


func _on_fac_add() -> void:
	if fac_world_id == "":
		return
	var factions: Dictionary = fac_data.get("factions", {})
	var fid := "faction"
	var k := 1
	while factions.has(fid):
		k += 1
		fid = "faction%d" % k
	factions[fid] = {"cities": [], "calendar": "", "calendar_alt": "", "festivals": []}
	fac_data["factions"] = factions
	fac_faction_id = fid
	_refresh_fac_factions()


func _on_fac_del() -> void:
	if fac_faction_id == "":
		return
	fac_data.get("factions", {}).erase(fac_faction_id)
	fac_faction_id = ""
	_refresh_fac_factions()


func _on_fac_id_changed(t: String) -> void:
	if fac_faction_id == "" or t.is_empty() or t == fac_faction_id:
		return
	var factions: Dictionary = fac_data.get("factions", {})
	if factions.has(t) or not factions.has(fac_faction_id):
		return
	factions[t] = factions[fac_faction_id]
	factions.erase(fac_faction_id)
	fac_faction_id = t
	_fac_syncing = true
	_refresh_fac_factions()
	_fac_syncing = false


func _on_fac_cal_picked(index: int) -> void:
	if _fac_syncing:
		return
	_fac_faction()["calendar"] = str(fac_cal_pick.get_item_metadata(index))


func _on_fac_alt_picked(index: int) -> void:
	if _fac_syncing:
		return
	_fac_faction()["calendar_alt"] = str(fac_alt_pick.get_item_metadata(index))


## 分配下发（批D 前置批复的「实践」）：势力模板写进成员城市文件；城市字段仍是权威覆盖项。
func _on_fac_apply() -> void:
	if fac_faction_id == "":
		return
	_save_key("fac:" + fac_world_id)  # 先把势力模板落盘，再下发
	var n := SettingsStore.apply_faction(fac_world_id, fac_faction_id)
	if n < 0:
		_set_status(UiText.t("下发失败：势力不存在"))
		return
	_refresh_cities()
	_select_city(current_city_id)
	_set_status(UiText.f("已把「%s」的历法与节日分配下发到 %d 座成员城市", [fac_faction_id, n]))


func _save_fac_tab() -> void:
	if fac_world_id.is_empty():
		_set_status(UiText.t("没有可保存的世界势力"))
		return
	var wid := fac_world_id
	if not _save_key("fac:" + wid):
		return
	_save_zh_names_if_dirty()
	_refresh_fac_worlds()
	_select_fac_world(wid)
	_set_status(UiText.f("已保存 Worlds/%s.factions.json 与本地化", [wid]))


# ———————— 重命名（批D 批复：改 id 时所有引用者同步）——————

func _open_rename(kind: String, old_id: String) -> void:
	if old_id.is_empty():
		_set_status(UiText.t("先选中要重命名的实体"))
		return
	_rename_kind = kind
	_rename_old = old_id
	_rename_edit.text = old_id
	_rename_dialog.popup_centered()


## 重命名前先把所有脏文档落盘（引用同步以磁盘状态为准，避免草稿回滚改名）；
## 相关草稿键随后作废，强制下次从磁盘读新状态。
func _on_rename_confirmed() -> void:
	var new_id := _rename_edit.text.strip_edges()
	if new_id.is_empty() or new_id == _rename_old:
		_set_status(UiText.t("新 id 为空或与原 id 相同"))
		return
	_save_all()
	var err: Error
	match _rename_kind:
		"world":
			err = SettingsStore.rename_world(_rename_old, new_id)
		"city":
			err = SettingsStore.rename_city(_rename_old, new_id)
		"calendar":
			err = SettingsStore.rename_calendar(current_world_id, _rename_old, new_id)
		"felist":
			err = SettingsStore.rename_festival_list(fest_world_id, _rename_old, new_id)
		"fentry":
			err = SettingsStore.rename_festival_entry(fest_world_id, _rename_old, new_id)
		"faction":
			err = SettingsStore.rename_faction(fac_world_id, _rename_old, new_id)
		_:
			err = ERR_INVALID_PARAMETER
	if err != OK:
		_set_status(UiText.f("重命名失败（%d）——新 id 是否与现有实体冲突？", [err]))
		return
	# 旧文档键的草稿与暂存全部作废：磁盘上的新状态才是事实
	var stale: Array = []
	match _rename_kind:
		"world":
			stale = ["world:" + _rename_old, "phen:" + _rename_old, "fest:" + _rename_old, "fac:" + _rename_old]
			for cid in SettingsStore.list_city_ids():
				if str(SettingsStore.load_city(cid).get("world", "")) == new_id:
					stale.append("city:" + cid)
		"city":
			stale = ["city:" + _rename_old]
		"calendar":
			stale = ["world:" + current_world_id]
		"felist":
			stale = ["fest:" + fest_world_id]
		"faction":
			stale = ["fac:" + fac_world_id]
	for k in stale:
		_stash.erase(str(k))
		_remove_draft(str(k))
	_refresh_worlds()
	_select_world(current_world_id)
	_refresh_cities()
	_select_city(current_city_id)
	_select_fest_world(fest_world_id)
	_select_fac_world(fac_world_id)
	_refresh_phen_worlds()
	_select_phen_world(phen_world_id)
	_set_status(UiText.f("已重命名 %s → %s（引用同步完成）", [_rename_old, new_id]))
