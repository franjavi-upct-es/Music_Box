FROM denoland/deno:2.5.6
WORKDIR /app
COPY main.ts .
RUN deno cache main.ts
VOLUME /data
EXPOSE 8080
# Network to reach Supabase; read/write only its own data folder; env for its config.
CMD ["run", "--allow-net", "--allow-env", "--allow-read=/data", "--allow-write=/data", "main.ts"]
