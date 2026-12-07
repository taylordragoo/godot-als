class_name ALSOverlayMenu
extends CenterContainer

signal selected(mode: ALSPlayer.Overlay)

const OPTIONS := [ALSPlayer.Overlay.TORCH, ALSPlayer.Overlay.RIFLE, ALSPlayer.Overlay.PISTOL_TWO_HANDED,
		ALSPlayer.Overlay.PISTOL_ONE_HANDED, ALSPlayer.Overlay.INJURED, ALSPlayer.Overlay.DEFAULT,
		ALSPlayer.Overlay.BOX, ALSPlayer.Overlay.BOW, ALSPlayer.Overlay.BINOCULARS]
const LABELS := ["Torch", "Rifle", "Pistol Two Handed", "Pistol One Handed", "Injured", "Default", "Box", "Bow", "Binoculars"]
var _labels: Array[Label] = []
var _index := 0

func _ready() -> void:
	var rows := VBoxContainer.new()
	rows.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(rows)
	for title in LABELS:
		var label := Label.new()
		label.text = title
		label.custom_minimum_size = Vector2(220, 32)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		rows.add_child(label)
		_labels.append(label)
	hide()

func open(mode: ALSPlayer.Overlay) -> void:
	_index = OPTIONS.find(mode)
	_highlight()
	show()

func step(direction: int) -> void:
	_index = posmod(_index + direction, OPTIONS.size())
	_highlight()

func confirm() -> void:
	hide()
	selected.emit(OPTIONS[_index])

func _highlight() -> void:
	for i in _labels.size():
		var style := StyleBoxFlat.new()
		style.bg_color = Color(0.12, 0.21, 0.25, 0.96) if i == _index else Color(0.08, 0.08, 0.08, 0.72)
		if i == _index:
			style.border_width_left = 3
			style.border_color = Color.WHITE
		_labels[i].add_theme_stylebox_override("normal", style)
