"""
Database module — PostgreSQL connection and job CRUD operations.
"""

import os
import psycopg2
from psycopg2.extras import RealDictCursor
from contextlib import contextmanager

DATABASE_URL = os.environ["DATABASE_URL"]


@contextmanager
def get_connection():
    """Yield a psycopg2 connection from the pool, auto-closing on exit."""
    conn = psycopg2.connect(DATABASE_URL)
    try:
        yield conn
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def create_job(job_type: str, input_key: str, srt_key: str = None, output_format: str = None) -> dict:
    """Insert a new job with status PENDING and return the full row."""
    with get_connection() as conn:
        with conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                """
                INSERT INTO jobs (type, input_key, srt_key, output_format)
                VALUES (%s, %s, %s, %s)
                RETURNING *
                """,
                (job_type, input_key, srt_key, output_format),
            )
            return dict(cur.fetchone())


def get_job(job_id: str) -> dict | None:
    """Fetch a single job by its UUID."""
    with get_connection() as conn:
        with conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute("SELECT * FROM jobs WHERE id = %s", (job_id,))
            row = cur.fetchone()
            return dict(row) if row else None


def update_job_status(job_id: str, status: str, output_key: str = None, error_message: str = None):
    """Update job status and optionally set output_key or error_message."""
    with get_connection() as conn:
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
