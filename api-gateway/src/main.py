"""
API Gateway — FastAPI application for the Distributed Media Pipeline.

Endpoints:
  GET  /health           → Health check
  POST /upload-url       → Get a presigned URL to upload a file to MinIO
  POST /jobs             → Submit a new video processing job
  GET  /jobs/{job_id}    → Check the status of a job
"""

import uuid
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel, Field
from typing import Optional

from src.database import create_job, get_job
from src.s3_client import get_upload_url, get_download_url
from src.celery_app import celery_app

app = FastAPI(
    title="Distributed Media Pipeline",
    description="API Gateway for submitting and tracking video processing jobs.",
    version="1.0.0",
)


# ────────────────────────────────────────────
# Request / Response Models
# ────────────────────────────────────────────

class JobRequest(BaseModel):
    """Request body for creating a new job."""
    type: str = Field(..., description="Job type: overlay, transcode, or extract")
    input_key: str = Field(..., description="S3 key of the uploaded input file")
    srt_key: Optional[str] = Field(None, description="S3 key of .srt file (required for overlay)")
    output_format: Optional[str] = Field("mp3", description="Audio format for extract jobs")


class JobResponse(BaseModel):
    """Response body returned when a job is created or queried."""
    id: str
    type: str
    status: str
    input_key: str
    srt_key: Optional[str] = None
    output_key: Optional[str] = None
    output_format: Optional[str] = None
    error_message: Optional[str] = None
    download_url: Optional[str] = None
    created_at: str
    updated_at: str


# ────────────────────────────────────────────
# Endpoints
# ────────────────────────────────────────────

@app.get("/health")
def health_check():
    """Simple health check for Docker and load balancers."""
    return {"status": "ok"}


@app.post("/upload-url")
def generate_upload_url(filename: str):
    """
    Generate a presigned PUT URL so the client can upload a file
    directly to MinIO without routing bytes through the gateway.
    """
    result = get_upload_url(filename)
    return result


@app.post("/jobs", response_model=JobResponse)
def submit_job(request: JobRequest):
    """
    Submit a new video processing job.

    Steps:
      1. Validate the request.
      2. Insert a PENDING job row into PostgreSQL.
      3. Dispatch the task to the Celery worker queue via RabbitMQ.
      4. Return the job ID immediately (async processing).
    """
    # Validate: overlay jobs require an .srt file
    if request.type == "overlay" and not request.srt_key:
        raise HTTPException(status_code=400, detail="Overlay jobs require 'srt_key'.")

    if request.type not in ("overlay", "transcode", "extract"):
        raise HTTPException(status_code=400, detail=f"Invalid job type: '{request.type}'. Must be overlay, transcode, or extract.")

    # 1. Persist job in PostgreSQL
    job = create_job(
        job_type=request.type,
        input_key=request.input_key,
        srt_key=request.srt_key,
        output_format=request.output_format,
    )

    # 2. Dispatch to Celery (this sends a message to RabbitMQ and returns immediately)
    celery_app.send_task(
        "src.tasks.process_video",
        kwargs={
            "job_id": str(job["id"]),
            "job_type": job["type"],
            "input_key": job["input_key"],
            "srt_key": job.get("srt_key"),
            "output_format": job.get("output_format"),
        },
        queue="video_tasks",
    )

    return _format_job_response(job)


@app.get("/jobs/{job_id}", response_model=JobResponse)
def get_job_status(job_id: str):
    """
    Poll the status of a job.

    If the job is COMPLETED, include a presigned download URL
    so the client can retrieve the processed output from MinIO.
    """
    # Validate UUID format
    try:
        uuid.UUID(job_id)
    except ValueError:
        raise HTTPException(status_code=400, detail="Invalid job ID format.")

    job = get_job(job_id)
    if not job:
        raise HTTPException(status_code=404, detail="Job not found.")

    return _format_job_response(job)


# ────────────────────────────────────────────
# Helpers
# ────────────────────────────────────────────

def _format_job_response(job: dict) -> dict:
    """Convert a DB row dict into the API response format."""
    response = {
        "id": str(job["id"]),
        "type": job["type"],
        "status": job["status"],
        "input_key": job["input_key"],
        "srt_key": job.get("srt_key"),
        "output_key": job.get("output_key"),
        "output_format": job.get("output_format"),
        "error_message": job.get("error_message"),
        "download_url": None,
        "created_at": str(job["created_at"]),
        "updated_at": str(job["updated_at"]),
    }

    # Generate a presigned download URL if the job is completed
    if job["status"] == "COMPLETED" and job.get("output_key"):
        response["download_url"] = get_download_url(job["output_key"])

    return response
