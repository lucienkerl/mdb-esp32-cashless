FROM denoland/deno:2.5.6
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg && rm -rf /var/lib/apt/lists/*
WORKDIR /whatsapp-worker
COPY *.ts ./
# client.ts and signature.ts are shared with the edge functions and mounted
# read-only at /supabase/functions/_shared/whatsapp (docker-compose.yml).
USER deno
CMD ["deno", "run", "--no-lock", "--allow-net", "--allow-env", "--allow-read=/tmp", "--allow-write=/tmp", "--allow-run=ffmpeg,ffprobe", "main.ts"]
