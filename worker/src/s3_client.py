"""
S3 Client — Worker-side MinIO interaction for downloading inputs and uploading outputs.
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


def download_file(key: str, local_path: str, bucket: str = None):
    """Download a file from MinIO to a local path."""
    bucket = bucket or UPLOAD_BUCKET
    s3_client.download_file(bucket, key, local_path)


def upload_file(local_path: str, key: str, bucket: str = None):
    """Upload a local file to MinIO."""
    bucket = bucket or OUTPUT_BUCKET
    s3_client.upload_file(local_path, bucket, key)
