#!/usr/bin/env bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
out="${REEL_OUTPUT_DIR:-build/travel-reel}"
title="${REEL_TITLE:-Swiss Road Trip}"
input="${REEL_INPUT:-.dart_tool/travel-release/reel}"
mkdir -p "$out"
credits="Mapzen Terrain Tiles · Produced using Copernicus data and information funded by the European Union – EU-DEM layers. Austria terrain data © offene Daten Österreichs – Digitales Geländemodell (DGM) Österreich. SRTM and GMTED2010 data courtesy of the U.S. Geological Survey. ETOPO1 © NOAA. Borders and water · Natural Earth."
node tool/travel_reel/music.js "$input/music.wav"
node tool/travel_reel/render.js pipe | ffmpeg -hide_banner -v error -y -filter_threads "${REEL_THREADS:-0}" \
  -f rawvideo -pixel_format rgba -video_size 1080x1920 -framerate 30 -i pipe:0 \
  -i "$input/music.wav" -map 0:v -map 1:a -map_metadata -1 -t 24 \
  -vf 'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p' \
  -colorspace bt709 -color_primaries bt709 -color_trc bt709 \
  -c:v libx264 -threads:v "${REEL_THREADS:-0}" -preset fast -crf 18 -maxrate 6000k -bufsize 8000k -g 60 \
  -movflags +faststart -c:a aac -b:a 192k -ar 48000 \
  -metadata title="$title" -metadata artist="MileCatch" \
  -metadata comment="$credits Locations · GeoNames (CC BY 4.0)." "$out/render.partial.mp4"
mv "$out/render.partial.mp4" "$out/${REEL_FILENAME:-Swiss-Road-Trip.mp4}"
