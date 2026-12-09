--!strict
-- Pictures the menus need that Roblox's GUI cannot draw, as pixels for EditableImages
-- (HudArt): Battle Setup's land and its two tanks on watch (crates/desktop/src/ui/
-- backdrop.rs), its searchlights' beam and floor grid, egui's soft shadows
-- (`Shadow::as_shape`) and its elliptical washes (`paint::radial`, `paint::vignette`).
-- It touches no instance, so the tests run it under Lune.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local VectorArt = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("VectorArt"))

local BackdropArt = {}

export type Image = VectorArt.Image

-- A colour stop: its share of the way (or of the radii), colour and opacity.
export type Stop = { number }

local function channels(color: number): (number, number, number)
	return bit32.band(bit32.rshift(color, 16), 0xff) / 255,
		bit32.band(bit32.rshift(color, 8), 0xff) / 255,
		bit32.band(color, 0xff) / 255
end

local function toByte(channel: number): number
	return math.floor(math.clamp(channel, 0, 1) * 255 + 0.5)
end

-- Writes premultiplied `r, g, b, a` as straight-alpha bytes at texel `index` (0-based).
local function writeTexel(pixels: buffer, index: number, r: number, g: number, b: number, a: number)
	if a <= 0 then
		return
	end
	local at = index * 4
	buffer.writeu8(pixels, at, toByte(r / a))
	buffer.writeu8(pixels, at + 1, toByte(g / a))
	buffer.writeu8(pixels, at + 2, toByte(b / a))
	buffer.writeu8(pixels, at + 3, toByte(a))
end

-- The biggest side an EditableImage takes.
BackdropArt.MOST_TEXELS = 1024

-- Soft shadows ------------------------------------------------------------------------

-- Texels across a shadow's blur: its fade is linear, which the image's own filtering
-- keeps, so a few texels carry it at any size.
local SHADOW_TEXELS_ACROSS_BLUR = 8

-- The blur egui gives a shadow of a `width` by `height` rect: its tessellator keeps a
-- blur under the rect's smaller side.
function BackdropArt.shadowBlur(width: number, height: number, blur: number): number
	return math.clamp(blur, 0, math.max(math.min(width, height) - 0.1, 0))
end

-- A soft shadow's picture, white, for the caller to tint and fade (egui's
-- `Shadow::as_shape` of a `width` by `height` rect rounded `radius`, blurred `blur`):
-- the tessellator grows the corners by half the blur and feathers the outline linearly
-- across the whole blur, so the shadow is solid half a blur inside the rect's edge and
-- clear half a blur outside it. The picture spans the rect grown by half the blur on
-- every side, at the blur `shadowBlur` keeps.
function BackdropArt.softShadow(width: number, height: number, radius: number, blur: number): Image
	local smaller = math.min(width, height)
	blur = BackdropArt.shadowBlur(width, height, blur)
	local corner = math.min(radius + blur / 2, smaller / 2)
	local outerWidth, outerHeight = width + blur, height + blur
	local scale = math.min(
		if blur > 0 then SHADOW_TEXELS_ACROSS_BLUR / blur else 1,
		1,
		BackdropArt.MOST_TEXELS / outerWidth,
		BackdropArt.MOST_TEXELS / outerHeight
	)
	local columns = math.max(2, math.ceil(outerWidth * scale))
	local rows = math.max(2, math.ceil(outerHeight * scale))
	local pixels = buffer.create(columns * rows * 4)
	local halfWidth, halfHeight = width / 2 - corner, height / 2 - corner
	for row = 0, rows - 1 do
		local y = math.abs((row + 0.5) / rows * outerHeight - outerHeight / 2) - halfHeight
		for column = 0, columns - 1 do
			local x = math.abs((column + 0.5) / columns * outerWidth - outerWidth / 2) - halfWidth
			-- The signed distance to the rounded outline.
			local outside = math.sqrt(math.max(x, 0) ^ 2 + math.max(y, 0) ^ 2)
			local distance = outside + math.min(math.max(x, y), 0) - corner
			local alpha = if blur > 0
				then math.clamp(0.5 - distance / blur, 0, 1)
				elseif distance <= 0 then 1
				else 0
			writeTexel(pixels, row * columns + column, alpha, alpha, alpha, alpha)
		end
	end
	return { width = columns, height = rows, pixels = pixels }
end

-- Elliptical washes ---------------------------------------------------------------------

-- The colour at `distance` through `stops` ({share, colour, opacity}, shares rising),
-- premultiplied and interpolated as egui interpolates its vertices' colours. A
-- `vignette` is clear inside its first stop and holds its last past it
-- (`paint::vignette`); a radial gradient (`paint::radial`) holds its first inside and is
-- clear past its last.
local function washAt(
	stops: { Stop },
	distance: number,
	vignette: boolean
): (number, number, number, number)
	local first, last = stops[1], stops[#stops]
	if distance <= first[1] then
		if vignette and distance < first[1] then
			return 0, 0, 0, 0
		end
		local r, g, b = channels(first[2])
		return r * first[3], g * first[3], b * first[3], first[3]
	end
	if distance >= last[1] then
		if not vignette and distance > last[1] then
			return 0, 0, 0, 0
		end
		local r, g, b = channels(last[2])
		return r * last[3], g * last[3], b * last[3], last[3]
	end
	for index = 2, #stops do
		local below, above = stops[index - 1], stops[index]
		if distance <= above[1] then
			local t = (distance - below[1]) / math.max(above[1] - below[1], 1e-6)
			local r0, g0, b0 = channels(below[2])
			local r1, g1, b1 = channels(above[2])
			local a0, a1 = below[3], above[3]
			return r0 * a0 + (r1 * a1 - r0 * a0) * t,
				g0 * a0 + (g1 * a1 - g0 * a0) * t,
				b0 * a0 + (b1 * a1 - b0 * a0) * t,
				a0 + (a1 - a0) * t
		end
	end
	return 0, 0, 0, 0
end

-- An elliptical wash over a box, as a `size`-texel square picture the caller stretches
-- over it: each texel's colour through `stops` at its distance from the box's middle in
-- radii of `radiusX` and `radiusY` shares of the box's width and height. A wash whose
-- radii are its box's half (0.5) reaches its last stop at the box's edge.
function BackdropArt.wash(
	size: number,
	radiusX: number,
	radiusY: number,
	stops: { Stop },
	vignette: boolean
): Image
	local pixels = buffer.create(size * size * 4)
	for row = 0, size - 1 do
		local v = ((row + 0.5) / size - 0.5) / radiusY
		for column = 0, size - 1 do
			local u = ((column + 0.5) / size - 0.5) / radiusX
			local r, g, b, a = washAt(stops, math.sqrt(u * u + v * v), vignette)
			writeTexel(pixels, row * size + column, r, g, b, a)
		end
	end
	return { width = size, height = size, pixels = pixels }
end

-- The searchlight ---------------------------------------------------------------------

-- A searchlight's strength along it, from its foot (`.backdrop-beams i`), and its width
-- at its foot as a share of its width at its far end.
BackdropArt.BEAM_STOPS = { { 0, 0.25 }, { 0.45, 0.063 }, { 0.8, 0 }, { 1, 0 } }
BackdropArt.BEAM_FOOT_SHARE = 0.08

-- A searchlight's picture, white: the beam in its upper half, its foot at the middle,
-- so the picture turns about the foot. `width` by `2 * length` texels.
function BackdropArt.beam(width: number, length: number, opacity: number): Image
	local rows = 2 * length
	local pixels = buffer.create(width * rows * 4)
	local stops = BackdropArt.BEAM_STOPS
	for row = 0, length - 1 do
		local along = 1 - (row + 0.5) / length
		local strength = 0
		for index = 2, #stops do
			local below, above = stops[index - 1], stops[index]
			if along <= above[1] then
				local t = (along - below[1]) / (above[1] - below[1])
				strength = below[2] + (above[2] - below[2]) * t
				break
			end
		end
		local half = (BackdropArt.BEAM_FOOT_SHARE + (1 - BackdropArt.BEAM_FOOT_SHARE) * along) / 2
		for column = 0, width - 1 do
			local across = math.abs((column + 0.5) / width - 0.5)
			local cover = math.clamp((half - across) * width + 0.5, 0, 1)
			local alpha = strength * opacity * cover
			writeTexel(pixels, row * width + column, alpha, alpha, alpha, alpha)
		end
	end
	return { width = width, height = rows, pixels = pixels }
end

-- The floor ----------------------------------------------------------------------------

-- The floor (`.backdrop-floor`): its far edge as a share of the screen's height, its
-- depth, its grid's cell, the perspective it tilts under (CSS px) and its tilt
-- (degrees), its lines' strength, and the shares of its depth over which it fades in.
BackdropArt.FLOOR_HORIZON = 0.6
BackdropArt.FLOOR_DEPTH = 0.7
BackdropArt.FLOOR_CELL = 64
BackdropArt.FLOOR_PERSPECTIVE = 500
BackdropArt.FLOOR_TILT = 62
BackdropArt.FLOOR_LINE_ALPHA = 0.11
BackdropArt.FLOOR_FADE = { 0.25, 0.9 }
-- How finely the floor's near edge is found, and the faintest line worth drawing.
local FLOOR_NEAR_STEP = 4
local FLOOR_FAINTEST = 0.002
-- The most strengths along a line a UIGradient keeps (it takes 20 keypoints).
local FLOOR_MOST_FADES = 18

export type FloorLine = {
	from: Vector2,
	to: Vector2,
	-- Strengths along the line: {share of the way, opacity}.
	fades: { { number } },
}

-- The floor's lines on a `width` by `height` screen (backdrop.rs `floor_lines`): the
-- grid laid flat from the horizon toward the viewer, as the tilted plane projects it,
-- fading in from the distance. Across lines span the screen at one strength; each line
-- along the floor fades from its far end (the original draws it in short pieces).
function BackdropArt.floorLines(width: number, height: number): { FloorLine }
	local horizon = height * BackdropArt.FLOOR_HORIZON
	local depth = height * BackdropArt.FLOOR_DEPTH
	local tilt = math.rad(BackdropArt.FLOOR_TILT)
	local sin, cos = math.sin(tilt), math.cos(tilt)
	local perspective = BackdropArt.FLOOR_PERSPECTIVE
	local center = width / 2
	local function project(x: number, y: number): Vector2?
		local reach = perspective - y * sin
		if reach <= 1 then
			return nil
		end
		local scale = perspective / reach
		return Vector2.new(center + x * scale, horizon + y * cos * scale)
	end
	local fadeFrom, fadeTo = depth * BackdropArt.FLOOR_FADE[1], depth * BackdropArt.FLOOR_FADE[2]
	local function strength(y: number): number
		return math.clamp((y - fadeFrom) / (fadeTo - fadeFrom), 0, 1) * BackdropArt.FLOOR_LINE_ALPHA
	end
	-- How deep the floor shows before it passes under the screen's foot.
	local near = 0
	while true do
		local point = project(0, near + FLOOR_NEAR_STEP)
		if not point or point.Y > height or near > depth then
			break
		end
		near += FLOOR_NEAR_STEP
	end
	local lines: { FloorLine } = {}
	local cell = BackdropArt.FLOOR_CELL
	local y = cell
	while y <= near do
		local left, right = project(-width * 4, y), project(width * 4, y)
		local alpha = strength(y)
		if left and right and alpha > FLOOR_FAINTEST then
			table.insert(lines, { from = left, to = right, fades = { { 0, alpha }, { 1, alpha } } })
		end
		y += cell
	end
	-- Along: each line from where it starts to fade in to the floor's near edge, its
	-- strength that of each half-cell piece at the piece's middle.
	local x = -width
	while x <= width do
		local from, to = project(x, fadeFrom), project(x, near)
		if from and to and near > fadeFrom then
			local length = (to - from).Magnitude
			local pieces = {}
			local start = fadeFrom
			while start < near do
				local finish = math.min(start + cell / 2, near)
				local middle = project(x, (start + finish) / 2)
				if middle and length > 0 then
					table.insert(
						pieces,
						{ (middle - from).Magnitude / length, strength((start + finish) / 2) }
					)
				end
				start = finish
			end
			-- Keep the pieces a gradient can hold, evenly from the far end to the near.
			local fades = {}
			local count = #pieces
			local kept = math.min(count, FLOOR_MOST_FADES)
			for index = 1, kept do
				local pick = if kept > 1
					then 1 + math.floor((index - 1) * (count - 1) / (kept - 1) + 0.5)
					else 1
				table.insert(fades, pieces[pick])
			end
			if #fades > 0 and fades[#fades][2] > FLOOR_FAINTEST then
				table.insert(fades, 1, { 0, 0 })
				table.insert(fades, { 1, fades[#fades][2] })
				table.insert(lines, { from = from, to = to, fades = fades })
			end
		end
		x += cell
	end
	return lines
end

-- The land -------------------------------------------------------------------------------

-- The land's view (`LAND_VIEW`): it covers the screen, its foot on the screen's foot.
BackdropArt.LAND_VIEW = Vector2.new(1600, 900)

-- A layer's fill: a vertical gradient from `top` at the top of its shapes to `bottom` at
-- `stop` of the way to the view's foot, solid under it (`LandFill`).
type LandFill = { top: number, bottom: number, stop: number }
local FAR_FILL: LandFill = { top = 0x3a4f86, bottom = 0x22325a, stop = 0.5 }
local MID_FILL: LandFill = { top = 0x1b2a4c, bottom = 0x121d36, stop = 0.4 }
local NEAR_FILL: LandFill = { top = 0x0a1222, bottom = 0x0a1222, stop = 1 }

-- The land's layers, far to near, as the page draws them (`.backdrop-land`): each path's
-- first outline is the ridge, closed along the view's foot, the rest its pines.
local FAR_RIDGE = table.concat({
	"M-20 900L-20 525L20 554L60 540L100 519L140 535L180 538L220 526L260 543L300 561",
	"L340 564L380 577L420 587L460 609L500 591L540 582L580 597L620 610L660 579L700 592",
	"L740 590L780 616L820 616L860 590L900 591L940 616L980 616L1020 616L1060 616L1100 616",
	"L1140 616L1180 607L1220 596L1260 616L1300 604L1340 580L1380 566L1420 561L1460 546",
	"L1500 577L1540 581L1580 597L1620 616L1620 900Z",
})
local MID_RIDGE = table.concat({
	"M-20 900L-20 642L10 633L40 636L70 636L100 633L130 621L160 637L190 619L220 614",
	"L250 608L280 614L310 631L340 632L370 618L400 615L430 606L460 600L490 597L520 591",
	"L550 592L580 597L610 590L640 606L670 605L700 619L730 624L760 630L790 631L820 631",
	"L850 638L880 656L910 652L940 660L970 650L1000 654L1030 648L1060 641L1090 636",
	"L1120 648L1150 663L1180 648L1210 661L1240 644L1270 640L1300 626L1330 609L1360 629",
	"L1390 618L1420 623L1450 609L1480 607L1510 611L1540 596L1570 613L1600 629L1620 900Z",
	"M1441 634L1453 663L1448 663L1459 687L1452 687L1464 699L1417 699L1429 687L1422 687",
	"L1433 663L1428 663ZM1228 649L1236 668L1233 668L1240 683L1236 683L1243 690L1213 690",
	"L1221 683L1216 683L1224 668L1220 668ZM387 657L394 672L391 672L397 684L393 684",
	"L399 690L375 690L381 684L378 684L384 672L381 672ZM992 658L999 676L996 676L1003 690",
	"L999 690L1006 697L977 697L985 690L980 690L987 676L984 676ZM783 635L794 661L789 661",
	"L799 682L793 682L803 692L762 692L772 682L766 682L776 661L771 661ZM1427 654L1434 672",
	"L1431 672L1438 687L1434 687L1441 694L1412 694L1420 687L1415 687L1422 672L1419 672Z",
	"M1447 660L1453 676L1450 676L1457 689L1453 689L1459 695L1434 695L1440 689L1437 689",
	"L1443 676L1440 676ZM-15 630L-2 660L-8 660L4 684L-3 684L9 696L-39 696L-27 684L-34 684",
	"L-22 660L-28 660ZM1492 668L1498 682L1496 682L1501 693L1498 693L1503 699L1481 699",
	"L1487 693L1483 693L1489 682L1486 682ZM289 627L302 658L296 658L308 683L301 683",
	"L313 696L264 696L276 683L269 683L281 658L275 658ZM1094 652L1102 670L1099 670",
	"L1106 685L1101 685L1109 692L1080 692L1087 685L1082 685L1090 670L1086 670ZM323 638",
	"L333 662L328 662L338 681L332 681L342 691L304 691L313 681L308 681L317 662L312 662Z",
	"M1242 639L1253 665L1248 665L1259 687L1252 687L1263 697L1221 697L1231 687L1225 687",
	"L1236 665L1230 665ZM797 660L803 674L800 674L806 685L803 685L808 691L786 691L791 685",
	"L788 685L794 674L791 674ZM1487 662L1494 678L1491 678L1497 691L1494 691L1500 697",
	"L1475 697L1481 691L1477 691L1483 678L1480 678ZM1445 667L1451 682L1448 682L1454 693",
	"L1450 693L1456 699L1433 699L1439 693L1435 693L1441 682L1438 682ZM1393 630L1406 661",
	"L1400 661L1413 687L1405 687L1418 700L1368 700L1380 687L1373 687L1385 661L1379 661Z",
	"M1234 646L1244 667L1239 667L1248 684L1243 684L1251 692L1218 692L1226 684L1221 684",
	"L1229 667L1225 667ZM1173 629L1186 658L1180 658L1192 682L1185 682L1197 694L1150 694",
	"L1162 682L1155 682L1166 658L1160 658ZM365 653L374 673L370 673L378 691L373 691",
	"L382 699L348 699L357 691L352 691L360 673L356 673ZM896 652L905 672L901 672L909 688",
	"L904 688L912 696L881 696L888 688L884 688L892 672L888 672ZM1185 654L1194 673L1190 673",
	"L1198 689L1193 689L1201 697L1170 697L1177 689L1173 689L1181 673L1177 673ZM673 655",
	"L681 672L677 672L684 686L680 686L687 693L660 693L666 686L662 686L669 672L666 672Z",
	"M1596 627L1610 658L1604 658L1616 684L1609 684L1621 696L1571 696L1584 684L1576 684",
	"L1589 658L1582 658ZM1410 625L1424 655L1418 655L1430 680L1422 680L1434 692L1386 692",
	"L1398 680L1391 680L1403 655L1397 655ZM1038 660L1045 675L1042 675L1048 689L1045 689",
	"L1051 695L1025 695L1032 689L1028 689L1034 675L1031 675ZM894 639L906 666L901 666",
	"L912 689L905 689L916 699L872 699L883 689L877 689L888 666L882 666ZM771 657L778 674",
	"L775 674L781 688L777 688L784 694L757 694L764 688L760 688L767 674L763 674ZM252 639",
	"L264 664L259 664L269 685L263 685L273 695L232 695L242 685L236 685L246 664L241 664Z",
	"M901 647L911 670L906 670L915 689L910 689L919 698L883 698L892 689L886 689L895 670",
	"L891 670ZM574 630L586 657L581 657L592 679L585 679L596 690L553 690L564 679L557 679",
	"L568 657L563 657ZM470 640L480 664L476 664L485 683L479 683L489 692L451 692L461 683",
	"L455 683L465 664L460 664ZM1166 651L1174 669L1170 669L1178 685L1173 685L1181 692",
	"L1151 692L1158 685L1154 685L1161 669L1157 669ZM1062 644L1071 665L1067 665L1075 682",
	"L1070 682L1079 691L1045 691L1053 682L1048 682L1057 665L1052 665ZM1248 636L1260 665",
	"L1254 665L1266 688L1259 688L1270 699L1225 699L1236 688L1229 688L1241 665L1235 665Z",
	"M1472 642L1484 668L1479 668L1489 689L1483 689L1493 700L1452 700L1462 689L1456 689",
	"L1466 668L1461 668ZM21 636L33 663L28 663L39 685L32 685L43 696L0 696L10 685L4 685",
	"L15 663L9 663ZM1167 624L1180 654L1175 654L1186 679L1179 679L1191 690L1144 690",
	"L1156 679L1148 679L1160 654L1154 654ZM203 658L210 673L207 673L213 685L209 685",
	"L215 691L191 691L197 685L193 685L199 673L196 673ZM119 666L125 679L122 679L128 691",
	"L125 691L130 696L108 696L114 691L110 691L116 679L113 679ZM1531 654L1538 671L1535 671",
	"L1542 685L1538 685L1545 691L1517 691L1524 685L1520 685L1527 671L1524 671ZM312 635",
	"L323 661L318 661L328 682L322 682L332 692L291 692L301 682L295 682L305 661L300 661Z",
	"M728 624L742 656L736 656L749 682L741 682L754 694L703 694L716 682L708 682L721 656",
	"L715 656ZM1085 633L1097 660L1092 660L1103 683L1096 683L1107 694L1063 694L1074 683",
	"L1067 683L1078 660L1073 660ZM663 660L669 674L666 674L672 686L669 686L675 692L651 692",
	"L657 686L654 686L659 674L657 674ZM1305 623L1318 654L1312 654L1324 679L1317 679",
	"L1329 692L1280 692L1292 679L1285 679L1297 654L1291 654ZM1498 641L1508 664L1503 664",
	"L1512 682L1507 682L1516 691L1480 691L1489 682L1483 682L1492 664L1488 664ZM325 638",
	"L335 662L330 662L340 682L334 682L344 692L305 692L315 682L309 682L319 662L314 662Z",
	"M108 656L116 674L112 674L120 689L115 689L123 696L93 696L101 689L96 689L104 674",
	"L100 674ZM892 651L902 673L897 673L906 691L901 691L910 700L874 700L883 691L878 691",
	"L887 673L882 673ZM103 647L113 668L108 668L117 685L112 685L120 693L87 693L95 685",
	"L90 685L98 668L94 668ZM-13 664L-7 677L-10 677L-4 689L-8 689L-2 694L-24 694L-19 689",
	"L-22 689L-16 677L-19 677ZM130 660L138 678L134 678L141 692L137 692L144 699L116 699",
	"L123 692L118 692L126 678L122 678ZM1255 634L1267 661L1262 661L1272 683L1266 683",
	"L1277 694L1233 694L1244 683L1238 683L1248 661L1243 661ZM1382 630L1396 660L1389 660",
	"L1402 686L1394 686L1407 698L1357 698L1370 686L1362 686L1375 660L1369 660ZM1065 641",
	"L1076 664L1071 664L1081 684L1075 684L1084 693L1046 693L1056 684L1050 684L1060 664",
	"L1055 664ZM647 645L657 668L653 668L662 686L656 686L665 695L630 695L639 686L633 686",
	"L642 668L638 668ZM911 638L922 664L917 664L928 686L921 686L932 697L889 697L900 686",
	"L894 686L904 664L899 664ZM1018 640L1030 666L1024 666L1035 688L1028 688L1039 699",
	"L997 699L1007 688L1001 688L1011 666L1006 666ZM1366 625L1380 656L1374 656L1386 682",
	"L1379 682L1391 694L1341 694L1354 682L1346 682L1359 656L1352 656ZM779 631L792 662",
	"L786 662L798 687L791 687L803 700L754 700L766 687L759 687L771 662L765 662ZM567 660",
	"L573 675L570 675L576 687L573 687L579 693L555 693L561 687L557 687L563 675L560 675Z",
	"M1428 639L1439 665L1434 665L1444 687L1438 687L1449 697L1407 697L1417 687L1411 687",
	"L1421 665L1416 665ZM1547 631L1559 658L1553 658L1564 681L1558 681L1569 692L1524 692",
	"L1535 681L1529 681L1540 658L1534 658ZM371 629L383 657L377 657L388 680L382 680",
	"L393 691L348 691L359 680L353 680L364 657L358 657ZM1482 634L1494 662L1488 662",
	"L1499 685L1493 685L1504 696L1459 696L1470 685L1464 685L1475 662L1469 662ZM1147 643",
	"L1157 666L1152 666L1162 685L1156 685L1165 694L1128 694L1138 685L1132 685L1141 666",
	"L1137 666ZM1410 646L1421 670L1416 670L1425 689L1420 689L1429 699L1391 699L1401 689",
	"L1395 689L1404 670L1400 670ZM424 637L435 663L430 663L440 684L434 684L444 694L403 694",
	"L413 684L407 684L418 663L412 663ZM628 658L635 675L632 675L639 689L635 689L641 696",
	"L614 696L621 689L617 689L624 675L621 675Z",
})
local NEAR_RIDGE = table.concat({
	"M-20 900L-20 774L30 783L80 791L130 787L180 791L230 792L280 783L330 778L380 788",
	"L430 776L480 767L530 765L580 754L630 758L680 768L730 760L780 753L830 764L880 768",
	"L930 761L980 751L1030 755L1080 750L1130 757L1180 760L1230 766L1280 757L1330 753",
	"L1380 758L1430 769L1480 770L1530 772L1580 779L1620 900ZM144 733L159 766L152 766",
	"L166 793L158 793L171 806L118 806L131 793L123 793L136 766L130 766ZM1313 720L1331 760",
	"L1323 760L1339 793L1329 793L1345 809L1281 809L1297 793L1287 793L1303 760L1295 760Z",
	"M67 679L91 735L80 735L103 782L89 782L112 804L21 804L44 782L30 782L53 735L42 735Z",
	"M1279 685L1303 741L1292 741L1314 786L1301 786L1323 808L1235 808L1257 786L1243 786",
	"L1266 741L1255 741ZM152 661L180 726L167 726L193 779L177 779L203 805L100 805L126 779",
	"L110 779L136 726L123 726ZM1330 705L1350 751L1341 751L1360 790L1348 790L1367 809",
	"L1292 809L1311 790L1300 790L1318 751L1309 751ZM1277 681L1302 739L1290 739L1314 786",
	"L1300 786L1323 809L1230 809L1254 786L1240 786L1263 739L1251 739ZM1387 722L1404 760",
	"L1397 760L1412 792L1403 792L1418 807L1357 807L1372 792L1363 792L1378 760L1371 760Z",
	"M234 729L249 765L242 765L257 795L248 795L262 809L205 809L219 795L210 795L225 765",
	"L218 765ZM1546 726L1561 760L1554 760L1567 787L1559 787L1573 801L1519 801L1532 787",
	"L1524 787L1538 760L1531 760ZM1523 670L1550 733L1538 733L1563 784L1548 784L1573 810",
	"L1473 810L1498 784L1483 784L1508 733L1495 733ZM305 732L319 765L313 765L326 792",
	"L318 792L331 805L279 805L292 792L284 792L297 765L291 765ZM212 709L231 752L223 752",
	"L240 788L229 788L247 805L178 805L195 788L185 788L202 752L193 752Z",
})
local LAND_LAYERS = {
	{ path = FAR_RIDGE, fill = FAR_FILL },
	{ path = MID_RIDGE, fill = MID_FILL },
	{ path = NEAR_RIDGE, fill = NEAR_FILL },
}
-- A pine's outline: the tip, then down its right side tier by tier and up its left
-- (`PINE_POINTS`); its colour is the layer's at the middle of its tip and its foot.
local PINE_POINTS = 11
local PINE_FOOT = 6

-- The tanks on watch (`backdrop-tank` in icons.rs, `.backdrop-tank`): the outline in its
-- 132 by 52 view, their colour, and each one's top-left in the land's view, size and
-- whether it faces left (flipped).
local TANK_PATH =
	"M6 36h108a8 8 0 0 1 0 16H6a8 8 0 0 1 0-16zM0 36l9-11h102l9 11zM34 25l6-13 37-2 9 6v9zM84 13h46v4H84z"
local TANK_VIEW = Vector2.new(132, 52)
local TANK_COLOR = 0x070d19
local TANKS = {
	{ at = Vector2.new(70, 742), size = 1.5, flipped = false },
	{ at = Vector2.new(1530 - TANK_VIEW.X * 1.7, 736), size = 1.7, flipped = true },
}

-- The texel rows painted between pauses, so that no frame waits long on the land.
local PAUSE_ROWS = 64

export type LandTile = { left: number, width: number, image: Image }
export type Land = { top: number, tiles: { LandTile } }

local function mixChannels(from: number, to: number, t: number): (number, number, number)
	local r0, g0, b0 = channels(from)
	local r1, g1, b1 = channels(to)
	return r0 + (r1 - r0) * t, g0 + (g1 - g0) * t, b0 + (b1 - b0) * t
end

-- The land's three layers and the tanks on watch at `scale` texels a view unit, from the
-- top of the highest ridge to the view's foot, in tiles no wider than an EditableImage
-- takes. `pause`, if given, runs between pieces of the work, so a caller can spread it
-- over frames.
function BackdropArt.land(scale: number, pause: (() -> ())?): Land
	local view = BackdropArt.LAND_VIEW
	local layers = {}
	local landTop = view.Y
	for _, layer in LAND_LAYERS do
		local outlines = VectorArt.parse(layer.path)
		local top = view.Y
		for _, outline in outlines do
			for index = 2, #outline, 2 do
				top = math.min(top, outline[index])
			end
		end
		landTop = math.min(landTop, top)
		table.insert(layers, { outlines = outlines, fill = layer.fill, top = top })
	end
	-- Whole texel rows from the view's foot up past the highest peak.
	local height = math.ceil((view.Y - landTop) * scale)
	landTop = view.Y - height / scale
	local width = math.ceil(view.X * scale)
	-- Premultiplied red, green, blue and alpha per texel, painted over layer by layer.
	local paint = buffer.create(width * height * 16)

	-- Paints `polygons` (view units) over the texels of the box from texel `left`, `top`,
	-- `boxWidth` by `boxHeight`, in the colour `colorAt` gives a texel row.
	local function fill(
		polygons: { { number } },
		left: number,
		top: number,
		boxWidth: number,
		boxHeight: number,
		colorAt: (row: number) -> (number, number, number)
	)
		local placed = {}
		for _, polygon in polygons do
			local moved = table.create(#polygon)
			for index = 1, #polygon, 2 do
				moved[index] = polygon[index] * scale - left
				moved[index + 1] = (polygon[index + 1] - landTop) * scale - top
			end
			table.insert(placed, moved)
		end
		local coverage = VectorArt.coverage(placed, false, boxWidth, boxHeight)
		local large = pause ~= nil and boxHeight > PAUSE_ROWS
		if large then
			(pause :: () -> ())()
		end
		for row = 0, boxHeight - 1 do
			if large and row % PAUSE_ROWS == PAUSE_ROWS - 1 then
				(pause :: () -> ())()
			end
			local imageRow = top + row
			if imageRow < 0 or imageRow >= height then
				continue
			end
			local r, g, b = colorAt(imageRow)
			for column = 0, boxWidth - 1 do
				local share = math.min(coverage[row * boxWidth + column + 1], 1)
				local imageColumn = left + column
				if share > 0 and imageColumn >= 0 and imageColumn < width then
					local at = (imageRow * width + imageColumn) * 16
					local keep = 1 - share
					buffer.writef32(paint, at, r * share + buffer.readf32(paint, at) * keep)
					buffer.writef32(paint, at + 4, g * share + buffer.readf32(paint, at + 4) * keep)
					buffer.writef32(paint, at + 8, b * share + buffer.readf32(paint, at + 8) * keep)
					buffer.writef32(paint, at + 12, share + buffer.readf32(paint, at + 12) * keep)
				end
			end
		end
	end

	for _, layer in layers do
		local fillOf: LandFill = layer.fill
		local stop = layer.top + (view.Y - layer.top) * fillOf.stop
		local function colorAtView(y: number): (number, number, number)
			local share = math.clamp((y - layer.top) / math.max(stop - layer.top, 1), 0, 1)
			return mixChannels(fillOf.top, fillOf.bottom, share)
		end
		-- The ridge: its line from left to right, filled down to the view's foot under its
		-- ends (the outline's corners on the foot are left out, as backdrop.rs leaves them).
		local outline = layer.outlines[1]
		local ridge = table.create(#outline)
		for index = 3, #outline - 2 do
			table.insert(ridge, outline[index])
		end
		table.insert(ridge, outline[#outline - 3])
		table.insert(ridge, view.Y)
		table.insert(ridge, outline[3])
		table.insert(ridge, view.Y)
		fill({ ridge }, 0, 0, width, height, function(row: number)
			return colorAtView(landTop + (row + 0.5) / scale)
		end)
		if pause then
			pause()
		end
		for index = 2, #layer.outlines do
			local pine = layer.outlines[index]
			if #pine ~= 2 * PINE_POINTS then
				continue
			end
			local r, g, b = colorAtView((pine[2] + pine[2 * PINE_FOOT]) / 2)
			local minX, maxX, minY, maxY = math.huge, -math.huge, math.huge, -math.huge
			for point = 1, #pine, 2 do
				minX, maxX = math.min(minX, pine[point]), math.max(maxX, pine[point])
				minY, maxY = math.min(minY, pine[point + 1]), math.max(maxY, pine[point + 1])
			end
			local left = math.floor(minX * scale)
			local top = math.floor((minY - landTop) * scale)
			fill(
				{ pine },
				left,
				top,
				math.ceil(maxX * scale) - left + 1,
				math.ceil((maxY - landTop) * scale) - top + 1,
				function()
					return r, g, b
				end
			)
		end
		if pause then
			pause()
		end
	end

	-- The tanks, over the near ridge.
	local tankR, tankG, tankB = channels(TANK_COLOR)
	for _, tank in TANKS do
		local polygons = {}
		for _, polygon in VectorArt.parse(TANK_PATH) do
			local placed = table.create(#polygon)
			for index = 1, #polygon, 2 do
				local x = if tank.flipped then TANK_VIEW.X - polygon[index] else polygon[index]
				placed[index] = tank.at.X + x * tank.size
				placed[index + 1] = tank.at.Y + polygon[index + 1] * tank.size
			end
			table.insert(polygons, placed)
		end
		local left = math.floor(tank.at.X * scale)
		local top = math.floor((tank.at.Y - landTop) * scale)
		fill(
			polygons,
			left,
			top,
			math.ceil(TANK_VIEW.X * tank.size * scale) + 2,
			math.ceil(TANK_VIEW.Y * tank.size * scale) + 2,
			function()
				return tankR, tankG, tankB
			end
		)
	end
	if pause then
		pause()
	end

	-- Cut into tiles an EditableImage takes, as straight-alpha bytes.
	local count = math.ceil(width / BackdropArt.MOST_TEXELS)
	local tileWidth = math.ceil(width / count)
	local tiles: { LandTile } = {}
	for tile = 0, count - 1 do
		local first = tile * tileWidth
		local columns = math.min(tileWidth, width - first)
		local pixels = buffer.create(columns * height * 4)
		for row = 0, height - 1 do
			if pause and row % PAUSE_ROWS == PAUSE_ROWS - 1 then
				pause()
			end
			for column = 0, columns - 1 do
				local at = (row * width + first + column) * 16
				writeTexel(
					pixels,
					row * columns + column,
					buffer.readf32(paint, at),
					buffer.readf32(paint, at + 4),
					buffer.readf32(paint, at + 8),
					buffer.readf32(paint, at + 12)
				)
			end
		end
		table.insert(tiles, {
			left = first / scale,
			width = columns / scale,
			image = { width = columns, height = height, pixels = pixels },
		})
	end
	return { top = landTop, tiles = tiles }
end

return BackdropArt
