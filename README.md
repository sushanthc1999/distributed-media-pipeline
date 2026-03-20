# Distributed Media Pipeline

A distributed video processing engine that coordinates worker nodes to perform FFmpeg operations (overlay, transcode, extract) via a message queue architecture.

## Quick Start

### Prerequisites
- [Docker](https://docs.docker.com/get-docker/) and [Docker Compose](https://docs.docker.com/compose/install/)

### Run the System
```bash
# Start all services (Postgres, RabbitMQ, MinIO, API Gateway, Worker)
docker-compose up --build -d

# Scale workers (e.g., 3 workers)
docker-compose up --build -d --scale worker=3

# View logs
docker-compose logs -f api-gateway worker

# Shut down
docker-compose down
```

### Service URLs
| Service | URL | Credentials |
|---|---|---|
| API Gateway | http://localhost:8000 | — |
| API Docs (Swagger) | http://localhost:8000/docs | — |
| RabbitMQ Management | http://localhost:15672 | guest / guest |
| MinIO Console | http://localhost:9001 | minioadmin / minioadmin |

---

## API Usage

### 1. Get a Presigned Upload URL
```bash
curl -X POST "http://localhost:8000/upload-url?filename=sample.mp4"
```
Response:
```json
{
  "upload_url": "http://minio:9000/uploads/sample.mp4?...",
  "key": "sample.mp4",
  "bucket": "uploads"
}
```

### 2. Upload a File to MinIO
You can upload via the presigned URL or directly through the MinIO Console at `http://localhost:9001`. Navigate to the `uploads` bucket and drag-and-drop your file.

### 3. Submit a Job
```bash
# Transcode to 480p
curl -X POST http://localhost:8000/jobs \
  -H "Content-Type: application/json" \
  -d '{"type": "transcode", "input_key": "sample.mp4"}'

# Overlay subtitles (upload .srt file to MinIO first)
curl -X POST http://localhost:8000/jobs \
  -H "Content-Type: application/json" \
  -d '{"type": "overlay", "input_key": "sample.mp4", "srt_key": "sample.srt"}'

# Extract audio to mp3
curl -X POST http://localhost:8000/jobs \
  -H "Content-Type: application/json" \
  -d '{"type": "extract", "input_key": "sample.mp4", "output_format": "mp3"}'
```

### 4. Check Job Status
```bash
curl http://localhost:8000/jobs/{job_id}
```
Response (when completed):
```json
{
  "id": "...",
  "type": "transcode",
  "status": "COMPLETED",
  "output_key": "{job_id}/output_480p.mp4",
  "download_url": "http://minio:9000/outputs/..."
}
```

---

## Operational & Scale Strategy

### Observability & Alerting

#### Detecting Zombied Workers
A **zombie worker** is one that appears connected but is no longer processing tasks.

1. **Database-level monitoring**: A cron job or monitoring service queries:
   ```sql
   SELECT id FROM jobs
   WHERE status = 'PROCESSING'
   AND updated_at < NOW() - INTERVAL '30 minutes';
   ```
   Any results trigger an alert — a job should not remain in `PROCESSING` for longer than the maximum expected FFmpeg duration.

2. **RabbitMQ metrics → Prometheus + Grafana**:
   - Export RabbitMQ metrics using the built-in Prometheus plugin.
   - Alert on: `queue_depth > 50 AND consumer_count == 0` (jobs piling up with no workers).
   - Alert on: `consumer_count > 0 AND messages_delivered_rate == 0` (workers connected but not consuming).

3. **Celery-level monitoring**:
   - Use **Flower** (Celery's monitoring dashboard) to track active tasks, task durations, and failure rates.
   - Alert if average task duration exceeds 2x the historical median.

#### Alerts to Configure
| Alert | Condition | Severity |
|---|---|---|
| Stuck Jobs | jobs in PROCESSING > 30 min | Critical |
| Dead Workers | queue depth > 0 AND consumers = 0 | Critical |
| High Failure Rate | > 20% of jobs FAILED in last hour | Warning |
| Queue Backlog | queue depth > 500 | Warning |
| Disk Usage | MinIO storage > 80% capacity | Warning |

---

### Scale: From 10 to 10,000 Jobs/Hour

| Concern | At 10 jobs/hr | At 10,000 jobs/hr |
|---|---|---|
| **Workers** | 1–2 containers | Auto-scale with KEDA (Kubernetes Event-Driven Autoscaling) based on queue depth |
| **Message Broker** | Single RabbitMQ container | RabbitMQ cluster or migrate to AWS SQS for managed durability |
| **Object Storage** | Single MinIO container | AWS S3 with multi-region replication |
| **Database** | Single Postgres instance | Read replicas + connection pooling (PgBouncer) |
| **API Gateway** | Single FastAPI instance | Multiple replicas behind an ALB/Nginx with rate limiting |
| **FFmpeg** | CPU encoding | GPU-accelerated encoding (NVIDIA NVENC) on GPU-enabled instances |
| **Job Routing** | Single queue | Priority queues (e.g., paid users get a fast-lane queue) |

#### Key Architectural Changes at Scale
1. **KEDA + Kubernetes**: Workers auto-scale based on RabbitMQ queue depth. If pending messages > 100, scale from 2 → 20 pods. When idle, scale back to 2.
2. **Job Prioritization**: Introduce multiple queues (`video_tasks_high`, `video_tasks_low`). Route premium users to the high-priority queue.
3. **Chunked Processing**: For very large files (>2GB), split the video into segments, process in parallel across multiple workers, and merge the results.
4. **CDN Integration**: Serve completed outputs via CloudFront/CDN for faster client downloads.

---

### Agentic Orchestration: Natural Language → Multi-Step Pipelines

**Problem**: A user sends: *"Trim this video from 10–30s, then burn subtitles on top of the trimmed output."*

This requires chaining two jobs where the output of step 1 becomes the input of step 2.

#### Proposed Evolution

```
User Text Input
       │
       ▼
┌─────────────────────┐
│   LLM Planner Agent │  ← OpenAI / Anthropic API
│  (parses intent)    │
└────────┬────────────┘
         │ outputs a DAG (JSON)
         ▼
┌─────────────────────┐
│  Workflow Engine     │  ← Temporal.io or Apache Airflow
│  (executes DAG)     │
└────────┬────────────┘
         │ Step 1: trim
         ▼
    ┌─────────┐    output    ┌─────────┐
    │ Worker A │ ──────────► │ Worker B │
    │ (trim)   │             │(overlay) │
    └─────────┘              └─────────┘
```

#### Implementation Steps

1. **LLM Planner**: The API Gateway sends the user's text to an LLM with a structured prompt. The LLM returns a JSON execution plan:
   ```json
   {
     "steps": [
       {"id": 1, "action": "trim", "params": {"start": 10, "end": 30}},
       {"id": 2, "action": "overlay", "depends_on": 1, "params": {"srt_key": "subs.srt"}}
     ]
   }
   ```

2. **Workflow Engine (Temporal.io)**: Replace simple Celery dispatch with Temporal workflows. Temporal handles:
   - Step ordering and dependency resolution (step 2 waits for step 1).
   - Automatic retries per step.
   - Workflow state persistence (survives gateway restarts).

3. **Expanded Worker Types**: Add new worker capabilities (trim, concatenate, add watermark, adjust speed). Each is a new Celery task that the Temporal workflow can invoke.

4. **Feedback Loop**: After each step, the LLM can inspect the intermediate result and decide if the pipeline needs adjustment (true "agentic" behavior).

This evolution is backward-compatible: simple single-step jobs (`POST /jobs`) continue to work exactly as before. Only the new `POST /agent-jobs` endpoint uses the LLM planner.
