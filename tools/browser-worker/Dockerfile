FROM mcr.microsoft.com/playwright/python:v1.64.1-noble
RUN apt-get update && apt-get install -y --no-install-recommends xvfb x11vnc novnc websockify fluxbox \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY worker.py index.html start.sh ./
RUN chmod +x start.sh && mkdir /data && chown pwuser:pwuser /data
USER pwuser
ENV DISPLAY=:99
EXPOSE 8765 6080
ENTRYPOINT ["/app/start.sh"]
