# pinned by digest: to update, take the new one from `docker buildx imagetools inspect python:3.12-slim`
FROM python:3.12-slim@sha256:df5f432ededef71dda688441d1e57f631b2427541ac6cce5cf65da41745d3f76
WORKDIR /app
COPY requirements.lock .
RUN pip install --no-cache-dir --require-hashes -r requirements.lock
COPY l1ne_relay.py .
# no program in the image can raise its privileges: the setuid and setgid bits come off (compose also drops every capability)
RUN find / -xdev -perm /6000 -type f -exec chmod a-s {} +
# the database holds push ids, tokens and secret hashes only; keep it on a volume. The folder must belong to the user the relay runs as (a new volume copies the owner from here), or the
# relay cannot create its database and stops at start.
RUN mkdir -p /data && chown nobody:nogroup /data
VOLUME /data
ENV L1NE_DB=/data/relay.db L1NE_PORT=8080
EXPOSE 8080
USER nobody
CMD ["python", "l1ne_relay.py"]
