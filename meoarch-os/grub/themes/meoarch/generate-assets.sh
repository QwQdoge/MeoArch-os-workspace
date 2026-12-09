#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
asset_tmp="$(mktemp -d)"
trap 'rm -rf -- "$asset_tmp"' EXIT

repo_root="$(cd -- "$script_dir/../../../.." && pwd)"
logo_svg="$repo_root/assets/icons/Logo.svg"
splash_png="$script_dir/../../splash.png"
syslinux_splash_png="$repo_root/meoarch-os/syslinux/splash.png"

[ -f "$logo_svg" ] || {
    echo "Canonical MeoArch logo is missing: $logo_svg" >&2
    exit 1
}

# Support both ImageMagick 7 (`magick`) and GraphicsMagick (`gm convert`) plus
# librsvg (`rsvg-convert`) for crisp anti-aliased vector gradients.
if command -v magick >/dev/null 2>&1; then
    img_convert() { magick "$@"; }
elif command -v gm >/dev/null 2>&1; then
    img_convert() { gm convert "$@"; }
else
    echo "Neither ImageMagick (magick) nor GraphicsMagick (gm) is installed." >&2
    exit 1
fi

render_svg() {
    local svg_in="$1"
    local width="$2"
    local height="$3"
    local png_out="$4"
    if command -v rsvg-convert >/dev/null 2>&1; then
        rsvg-convert -w "$width" -h "$height" -f png -o "$png_out" "$svg_in"
    else
        img_convert -background none "$svg_in" -resize "${width}x${height}!" \
            -depth 8 "PNG32:$png_out"
    fi
}

slice_9() {
    local source="$1"
    local stem="$2"
    local lw="$3" cw="$4" rw="$5"
    local th="$6" ch="$7" bh="$8"
    local x1="$lw"
    local x2=$((lw + cw))
    local y1="$th"
    local y2=$((th + ch))

    img_convert "$source" -crop "${lw}x${th}+0+0" +repage -depth 8 "PNG32:$script_dir/${stem}_nw.png"
    img_convert "$source" -crop "${cw}x${th}+${x1}+0" +repage -depth 8 "PNG32:$script_dir/${stem}_n.png"
    img_convert "$source" -crop "${rw}x${th}+${x2}+0" +repage -depth 8 "PNG32:$script_dir/${stem}_ne.png"
    img_convert "$source" -crop "${lw}x${ch}+0+${y1}" +repage -depth 8 "PNG32:$script_dir/${stem}_w.png"
    img_convert "$source" -crop "${cw}x${ch}+${x1}+${y1}" +repage -depth 8 "PNG32:$script_dir/${stem}_c.png"
    img_convert "$source" -crop "${rw}x${ch}+${x2}+${y1}" +repage -depth 8 "PNG32:$script_dir/${stem}_e.png"
    img_convert "$source" -crop "${lw}x${bh}+0+${y2}" +repage -depth 8 "PNG32:$script_dir/${stem}_sw.png"
    img_convert "$source" -crop "${cw}x${bh}+${x1}+${y2}" +repage -depth 8 "PNG32:$script_dir/${stem}_s.png"
    img_convert "$source" -crop "${rw}x${bh}+${x2}+${y2}" +repage -depth 8 "PNG32:$script_dir/${stem}_se.png"
}

# Keep the boot brand exact: rasterize the canonical repository SVG instead of
# redrawing or typesetting a second logo.
if command -v rsvg-convert >/dev/null 2>&1; then
    rsvg-convert -w 260 -h 117 --keep-aspect-ratio -f png -o "$asset_tmp/brand-raw.png" "$logo_svg"
    img_convert "$asset_tmp/brand-raw.png" -background none \
        -gravity center -extent 260x117 \
        -strip -depth 8 "PNG32:$script_dir/brand.png"
else
    img_convert -background none "$logo_svg" \
        -resize 260x117 \
        -gravity center -extent 260x117 \
        -strip -depth 8 "PNG32:$script_dir/brand.png"
fi

# Soft Material You / Pixel-style ambient radial backdrop. Menu text, logo, and
# selection states are rendered dynamically by GRUB so no fake UI is baked in.
cat >"$asset_tmp/splash.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="1920" height="1080" viewBox="0 0 1920 1080">
  <defs>
    <linearGradient id="base" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="#FAF9FE"/>
      <stop offset="50%" stop-color="#F7F5FC"/>
      <stop offset="100%" stop-color="#F5F2FB"/>
    </linearGradient>
    <radialGradient id="glow-tl" cx="8%" cy="8%" r="48%">
      <stop offset="0%" stop-color="#D7E0FF" stop-opacity="0.72"/>
      <stop offset="55%" stop-color="#E4E9FF" stop-opacity="0.32"/>
      <stop offset="100%" stop-color="#FAF9FE" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="glow-bl" cx="6%" cy="82%" r="42%">
      <stop offset="0%" stop-color="#ECDCF9" stop-opacity="0.65"/>
      <stop offset="55%" stop-color="#F3E9FC" stop-opacity="0.28"/>
      <stop offset="100%" stop-color="#F7F5FC" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="glow-r" cx="95%" cy="42%" r="44%">
      <stop offset="0%" stop-color="#E3D4FA" stop-opacity="0.68"/>
      <stop offset="55%" stop-color="#EFE6FD" stop-opacity="0.28"/>
      <stop offset="100%" stop-color="#F7F5FC" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="glow-br" cx="86%" cy="94%" r="42%">
      <stop offset="0%" stop-color="#F6DCEE" stop-opacity="0.62"/>
      <stop offset="50%" stop-color="#E1E6FF" stop-opacity="0.34"/>
      <stop offset="100%" stop-color="#F5F2FB" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="1920" height="1080" fill="url(#base)"/>
  <rect width="1920" height="1080" fill="url(#glow-tl)"/>
  <rect width="1920" height="1080" fill="url(#glow-bl)"/>
  <rect width="1920" height="1080" fill="url(#glow-r)"/>
  <rect width="1920" height="1080" fill="url(#glow-br)"/>
</svg>
SVG

render_svg "$asset_tmp/splash.svg" 1920 1080 "$asset_tmp/splash-raw.png"
img_convert "$asset_tmp/splash-raw.png" -strip -depth 8 "PNG24:$splash_png"
cp "$splash_png" "$script_dir/splash.png"

# Syslinux uses a 4:3 VESA menu. Derive its background from the same source so
# BIOS and UEFI boot paths keep one visual language.
img_convert "$splash_png" \
    -resize '640x480^' -gravity center -extent 640x480 \
    -strip -depth 8 "PNG24:$syslinux_splash_png"

# Nine-slice selection pill: 14px horizontal padding keeps menu labels comfortably
# inset from the pill edges, while 5px top/bottom slices (14px minimum height)
# fit cleanly inside each row without overlapping neighbouring entries.
cat >"$asset_tmp/select.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="32" height="14" viewBox="0 0 32 14">
  <defs>
    <linearGradient id="pill" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#7057B2"/>
      <stop offset="100%" stop-color="#60489C"/>
    </linearGradient>
  </defs>
  <rect x="0.5" y="0.5" width="31" height="13" rx="6.5" ry="5"
        fill="url(#pill)" stroke="#FFFFFF" stroke-opacity="0.24" stroke-width="1"/>
</svg>
SVG
render_svg "$asset_tmp/select.svg" 32 14 "$asset_tmp/select.png"
slice_9 "$asset_tmp/select.png" select 14 4 14 5 4 5

# Sleek rounded progress bar track and fill (height 10px: 3+4+3).
cat >"$asset_tmp/progress_bar.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="16" height="10" viewBox="0 0 16 10">
  <rect x="0.5" y="0.5" width="15" height="9" rx="4.5" ry="4.5"
        fill="#E9E1F8" stroke="#CFC2E8" stroke-width="1"/>
</svg>
SVG
render_svg "$asset_tmp/progress_bar.svg" 16 10 "$asset_tmp/progress_bar.png"
slice_9 "$asset_tmp/progress_bar.png" progress_bar 6 4 6 3 4 3

cat >"$asset_tmp/progress_highlight.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="16" height="10" viewBox="0 0 16 10">
  <defs>
    <linearGradient id="prog" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0%" stop-color="#6750A4"/>
      <stop offset="100%" stop-color="#846BC7"/>
    </linearGradient>
  </defs>
  <rect x="0" y="0" width="16" height="10" rx="5" ry="5" fill="url(#prog)"/>
</svg>
SVG
render_svg "$asset_tmp/progress_highlight.svg" 16 10 "$asset_tmp/progress_highlight.png"
slice_9 "$asset_tmp/progress_highlight.png" progress_highlight 6 4 6 3 4 3

# Subtle pill scrollbar thumb (vertical 3-slice: n, c, s) for long boot lists.
cat >"$asset_tmp/scrollbar_thumb.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="6" height="12" viewBox="0 0 6 12">
  <rect x="0" y="0" width="6" height="12" rx="3" ry="3" fill="#6750A4" fill-opacity="0.38"/>
</svg>
SVG
render_svg "$asset_tmp/scrollbar_thumb.svg" 6 12 "$asset_tmp/scrollbar_thumb.png"
img_convert "$asset_tmp/scrollbar_thumb.png" -crop "6x4+0+0" +repage -depth 8 "PNG32:$script_dir/scrollbar_thumb_n.png"
img_convert "$asset_tmp/scrollbar_thumb.png" -crop "6x4+0+4" +repage -depth 8 "PNG32:$script_dir/scrollbar_thumb_c.png"
img_convert "$asset_tmp/scrollbar_thumb.png" -crop "6x4+0+8" +repage -depth 8 "PNG32:$script_dir/scrollbar_thumb_s.png"

# Dark obsidian-violet rounded card for GRUB edit (E) and console (C) screens.
cat >"$asset_tmp/terminal_box.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40" viewBox="0 0 40 40">
  <rect x="0.5" y="0.5" width="39" height="39" rx="12" ry="12"
        fill="#1B1726" fill-opacity="0.96" stroke="#4D4366" stroke-width="1"/>
</svg>
SVG
render_svg "$asset_tmp/terminal_box.svg" 40 40 "$asset_tmp/terminal_box.png"
slice_9 "$asset_tmp/terminal_box.png" terminal_box 14 12 14 14 12 14

grub_mkfont="${GRUB_MKFONT:-$(command -v grub-mkfont || true)}"
if [ -n "$grub_mkfont" ]; then
    "$grub_mkfont" --name='MeoArch Sans' --size=24 --range=0x20-0x7e \
        --output="$script_dir/meoarch-sans-regular-24.pf2" \
        /usr/share/fonts/noto/NotoSans-Regular.ttf
    "$grub_mkfont" --name='MeoArch Sans' --bold --size=24 --range=0x20-0x7e \
        --output="$script_dir/meoarch-sans-bold-24.pf2" \
        /usr/share/fonts/noto/NotoSans-Bold.ttf
    "$grub_mkfont" --name='MeoArch Sans' --size=20 --range=0x20-0x7e \
        --output="$script_dir/meoarch-sans-regular-20.pf2" \
        /usr/share/fonts/noto/NotoSans-Regular.ttf
    "$grub_mkfont" --name='MeoArch Sans' --bold --size=20 --range=0x20-0x7e \
        --output="$script_dir/meoarch-sans-bold-20.pf2" \
        /usr/share/fonts/noto/NotoSans-SemiBold.ttf
    "$grub_mkfont" --name='MeoArch Sans' --size=18 --range=0x20-0x7e \
        --output="$script_dir/meoarch-sans-regular-18.pf2" \
        /usr/share/fonts/noto/NotoSans-Regular.ttf
    "$grub_mkfont" --name='MeoArch Mono' --size=16 --range=0x20-0x7e \
        --output="$script_dir/meoarch-mono-regular-16.pf2" \
        /usr/share/fonts/noto/NotoSansMono-Regular.ttf
else
    echo "grub-mkfont not found; keeping the checked-in PF2 font assets." >&2
fi

echo "Generated MeoArch GRUB theme assets in $script_dir"
