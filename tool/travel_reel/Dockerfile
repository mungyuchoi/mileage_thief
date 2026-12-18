# This Dockerfile is for the allowlisted context produced by stage.js.
FROM node:22-bookworm-slim AS dependencies
WORKDIR /app
COPY functions/package.json functions/package-lock.json functions/
COPY tool/travel_reel/package.json tool/travel_reel/package-lock.json tool/travel_reel/
RUN npm --prefix functions ci --omit=dev --include=optional --ignore-scripts --no-audit --no-fund \
 && npm --prefix tool/travel_reel ci --omit=dev --include=optional --ignore-scripts --no-audit --no-fund

FROM node:22-bookworm-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates ffmpeg fonts-nanum fonts-liberation2 fontconfig \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /app
ENV NODE_ENV=production \
    NODE_PATH=/app/functions/node_modules \
    REEL_ASSETS=/app/assets \
    REEL_KOREAN_FONT=/usr/share/fonts/truetype/nanum/NanumGothic.ttf \
    REEL_THREADS=2 \
    RAYON_NUM_THREADS=2 \
    MALLOC_ARENA_MAX=2
COPY --from=dependencies /app/ /app/
COPY functions/travel/ functions/travel/
COPY tool/travel_reel/ tool/travel_reel/
COPY asset/travel/ asset/travel/
COPY assets/ assets/
USER node
RUN node --check tool/travel_reel/worker.js \
 && node tool/travel_reel/check-image.js \
 && ffmpeg -v error -f lavfi -i color=size=96x160:rate=30 -f lavfi -i anullsrc=r=48000 \
      -t 0.1 -c:v libx264 -threads:v 2 -c:a aac -f null - \
 && ffprobe -v error -version
CMD ["node", "tool/travel_reel/worker.js"]
