"""
Celery Tasks — the core video processing task.

Flow:
  1. Update job status to PROCESSING in PostgreSQL.
  2. Download the input file from MinIO to /tmp.
  3. Run the appropriate FFmpeg command.
  4. Upload the processed output back to MinIO.
  5. Update job status to COMPLETED (or FAILED on error).
  6. Clean up local /tmp files.
"""

import os
import uuid
import logging
import psycopg2

from src.celery_app import celery_app
from src.s3_client import download_file, upload_file
from src.ffmpeg_utils import overlay, transcode, extract_audio

logger = logging.getLogger(__name__)

DATABASE_URL = os.environ["DATABASE_URL"]


def _update_job(job_id: str, status: str, output_key: str = None, error_message: str = None):
    """Direct DB update from the worker (no shared module with gateway)."""
    conn = psycopg2.connect(DATABASE_URL)
    try:
        with conn.cursor() as cur:
            cur.execute(
                """
                UPDATE jobs
                SET status = %s,
                    output_key = COALESCE(%s, output_key),
                    error_message = COALESCE(%s, error_message),
                    updated_at = NOW()
                WHERE id = %s
                """,
                (status, output_key, error_message, job_id),
            )
        conn.commit()
    finally:
        conn.close()


def _safe_remove(path: str):
    """Silently remove a file if it exists."""
    try:
        if path and os.path.exists(path):
            os.remove(path)
    except OSError:
        pass


@celery_app.task(bind=True, name="src.tasks.process_video", max_retries=2)
def process_video(self, job_id: str, job_type: str, input_key: str,
                  srt_key: str = None, output_format: str = "mp3"):
    """
    Main Celery task: download → process → upload → update DB.

    Decorated with bind=True so we can access self.retry() for automatic retries.
    """
    # Generate unique temp file paths to avoid collisions
    work_id = uuid.uuid4().hex[:8]
    tmp_dir = "/tmp"
    input_ext = os.path.splitext(input_key)[1] or ".mp4"
    input_path = os.path.join(tmp_dir, f"{work_id}_input{input_ext}")
    srt_path = os.path.join(tmp_dir, f"{work_id}_input.srt") if srt_key else None
    output_path = None

    try:
        # ── Step 1: Mark as PROCESSING ──
        logger.info(f"[{job_id}] Starting {job_type} job...")
        _update_job(job_id, "PROCESSING")

        # ── Step 2: Download input from MinIO ──
        logger.info(f"[{job_id}] Downloading {input_key}...")
        download_file(input_key, input_path)

        if srt_key:
            logger.info(f"[{job_id}] Downloading subtitle {srt_key}...")
            download_file(srt_key, srt_path)

        # ── Step 3: Run FFmpeg ──
        if job_type == "overlay":
            output_path = os.path.join(tmp_dir, f"{work_id}_output.mp4")
            overlay(input_path, srt_path, output_path)
            output_key = f"{job_id}/output.mp4"

        elif job_type == "transcode":
            output_path = os.path.join(tmp_dir, f"{work_id}_output.mp4")
            transcode(input_path, output_path)
            output_key = f"{job_id}/output_480p.mp4"

        elif job_type == "extract":
            fmt = output_format or "mp3"
            output_path = os.path.join(tmp_dir, f"{work_id}_output.{fmt}")
            extract_audio(input_path, output_path, audio_format=fmt)
            output_key = f"{job_id}/audio.{fmt}"

        else:
            raise ValueError(f"Unknown job type: {job_type}")

        # ── Step 4: Upload output to MinIO ──
        logger.info(f"[{job_id}] Uploading result to {output_key}...")
        upload_file(output_path, output_key)

        # ── Step 5: Mark as COMPLETED ──
        _update_job(job_id, "COMPLETED", output_key=output_key)
        logger.info(f"[{job_id}] ✅ Job completed successfully.")

    except Exception as exc:
        logger.error(f"[{job_id}] ❌ Job failed: {exc}")
        _update_job(job_id, "FAILED", error_message=str(exc)[:1000])

        # Retry the task with exponential backoff (60s, then 300s)
        raise self.retry(exc=exc, countdown=60 * (self.request.retries + 1))

    finally:
        # ── Step 6: Cleanup temp files ──
        _safe_remove(input_path)
        _safe_remove(srt_path)
        _safe_remove(output_path)
