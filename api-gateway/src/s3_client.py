"""
S3 Client module — MinIO presigned URL generation using boto3.
"""

import os
import boto3
from botocore.client import Config

MINIO_ENDPOINT = os.environ["MINIO_ENDPOINT"]
MINIO_ACCESS_KEY = os.environ["MINIO_ACCESS_KEY"]
MINIO_SECRET_KEY = os.environ["MINIO_SECRET_KEY"]
UPLOAD_BUCKET = os.environ.get("MINIO_UPLOAD_BUCKET", "uploads")
OUTPUT_BUCKET = os.environ.get("MINIO_OUTPUT_BUCKET", "outputs")

s3_client = boto3.client(
    "s3",
    endpoint_url=f"http://{MINIO_ENDPOINT}",
    aws_access_key_id=MINIO_ACCESS_KEY,
    aws_secret_access_key=MINIO_SECRET_KEY,
    config=Config(signature_version="s3v4"),
    region_name="us-east-1",
)


def get_upload_url(filename: str, expires_in: int = 3600) -> dict:
    """Generate a presigned PUT URL so the client can upload directly to MinIO."""
    key = f"{filename}"
    url = s3_client.generate_presigned_url(
        "put_object",
        Params={"Bucket": UPLOAD_BUCKET, "Key": key},
        ExpiresIn=expires_in,
    )
    return {"upload_url": url, "key": key, "bucket": UPLOAD_BUCKET}


def get_download_url(key: str, bucket: str = None, expires_in: int = 3600) -> str:
    """Generate a presigned GET URL so the client can download the processed output."""
    bucket = bucket or OUTPUT_BUCKET
    return s3_client.generate_presigned_url(
        "get_object",
        Params={"Bucket": bucket, "Key": key},
        ExpiresIn=expires_in,
    )
