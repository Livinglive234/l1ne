FROM python:3.12-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY l1ne_relay.py .
# the database holds push ids, tokens and secret hashes only; keep it on a volume
VOLUME /data
ENV L1NE_DB=/data/relay.db L1NE_PORT=8080
EXPOSE 8080
USER nobody
CMD ["python", "l1ne_relay.py"]
