# DESIGN.md — Architectural Decisions & Trade-Offs

## Overview

This system implements a **distributed media processing pipeline** using an event-driven architecture. Jobs are submitted via a REST API, queued through a message broker, and executed by independent worker nodes running FFmpeg.

## Architecture Pattern: Competing Consumers

The system follows the **Competing Consumers** pattern:

1. The **API Gateway** (FastAPI) acts as a producer — it accepts HTTP requests, persists job state, and publishes task messages to a queue.
2. **Worker Nodes** (Celery) act as consumers — they independently pull messages from the same queue and execute FFmpeg commands.
3. Workers are stateless and horizontally scalable. Adding a new worker is as simple as `docker-compose up --scale worker=N`.

This pattern was chosen over direct HTTP-based worker communication because:
- The Gateway doesn't need to know how many workers exist or where they are (elastic orchestration).
- Work distribution is automatic via RabbitMQ's round-robin delivery.
- No service discovery mechanism (Consul, etcd) is needed.

## Technology Choices

### FastAPI (API Gateway)
- **Why**: Async-native, automatic OpenAPI docs, Pydantic validation, excellent performance.
- **Alternative considered**: Flask — simpler but lacks native async support and auto-generated docs.

### Celery + RabbitMQ (Task Queue)
- **Why**: Celery is the de-facto standard for distributed task processing in Python. Combined with RabbitMQ, it provides:
  - `acks_late=True` — messages are acknowledged **after** task completion, not before. If a worker crashes, the message is automatically requeued.
  - `task_reject_on_worker_lost=True` — if the OS kills the worker (OOM), the message is requeued.
  - Built-in retry with exponential backoff.
  - Dead Letter Exchange (DLX) support for permanently failed tasks.
- **Alternative considered**: Redis as broker — simpler setup but lacks durable message persistence. A power outage could lose queued jobs.

### PostgreSQL (State Store)
- **Why**: ACID-compliant. Ensures job state transitions (PENDING → PROCESSING → COMPLETED) are atomic and durable. Supports indexing for monitoring queries (e.g., finding stuck jobs).
- **Alternative considered**: MongoDB — flexible schema but overkill for a well-defined job record.

### MinIO (Object Storage)
- **Why**: 100% S3-compatible API. The same `boto3` code works against MinIO locally and AWS S3 in production — just change the endpoint URL via environment variable. Zero code changes needed for cloud migration.
- **Alternative considered**: Shared Docker volume — simpler but doesn't translate to production (workers on different machines can't share a volume).

### Presigned URLs (Data Flow)
- **Why**: Video files can be 1-10 GB. Routing them through the API Gateway would:
  - Consume all gateway memory and bandwidth.
  - Create a single point of failure.
- Instead, the gateway generates a presigned PUT URL and the client uploads **directly** to MinIO. The gateway only handles lightweight JSON payloads.

## Resiliency & Recovery

### Worker Crash Mid-Processing

| Scenario | Behavior |
|---|---|
| Worker process crashes | TCP connection to RabbitMQ drops. RabbitMQ detects the disconnect and requeues the unacknowledged message. Another worker picks it up. |
| FFmpeg returns non-zero exit code | Task raises an exception. Celery retries up to 2 times with exponential backoff (60s, then 120s). |
| Worker OOM-killed by OS | `task_reject_on_worker_lost=True` ensures the message is rejected (not lost) and requeued. |
| All retries exhausted | Job status is set to `FAILED` in PostgreSQL with the error message. |

### Idempotency
Output files are written to `outputs/{job_id}/output.mp4`. If a retry re-processes the same job, it overwrites the same S3 key — no duplicate files are created.

## Trade-Offs & Limitations

| Decision | Trade-Off |
|---|---|
| `concurrency=1` per worker | Prevents FFmpeg CPU contention but requires more containers for throughput. Scaling is horizontal, not vertical. |
| Polling for job status | Simpler than WebSockets but adds latency. For production, consider Server-Sent Events (SSE) or WebSocket notifications. |
| Single RabbitMQ node | Sufficient for demo/interview. Production would use a RabbitMQ cluster or migrate to AWS SQS for managed durability. |
| No authentication | Out of scope for this assignment. Production would add JWT/API key auth on the gateway. |
