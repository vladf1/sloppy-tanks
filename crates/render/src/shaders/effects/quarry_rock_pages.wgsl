// The layout of the baked rock relief (`quarry_rock_bake.wgsl`), shared by the bake and
// the sandstone that samples it: the face page on the left half, the top page on the
// right, each repeating down v and, by its gutters, across u.

// Metres one repeat of each page covers.
const ROCK_FACE_METRES = 5.2;
const ROCK_TOP_METRES = 9.0;
// Share of a page's width that repeats its other edge on each side, so a filtered or
// mipmapped lookup at the seam never reads the neighbouring page.
const ROCK_PAGE_GUTTER = 0.0625;
// The steepest slope (metres per metre) a texel stores.
const ROCK_SLOPE_RANGE = 1.6;
