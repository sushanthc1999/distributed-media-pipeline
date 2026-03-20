FROM python:3.11-slim

# Install FFmpeg — required for all video processing tasks
RUN apt-get update && \
    apt-get install -y --no-install-recommends ffmpeg && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY src/ ./src/

# Run Celery worker with concurrency=1 to prevent FFmpeg processes
# from competing for CPU/memory on the same container.
CMD ["celery", "-A", "src.celery_app.celery_app", "worker", \
     "--loglevel=info", \
     "--concurrency=1", \
     "-Q", "video_tasks"]
