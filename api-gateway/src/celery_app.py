"""
Celery App — shared Celery instance used by the API Gateway to dispatch tasks.

The Gateway imports this to call `process_video.delay(...)`.
The Worker has its own celery_app.py with the same broker URL.
"""

import os
from celery import Celery

RABBITMQ_URL = os.environ["RABBITMQ_URL"]

celery_app = Celery(
    "video_tasks",
    broker=RABBITMQ_URL,
)

# Declare the task signature so the gateway can call .delay()
# without importing the worker code directly.
celery_app.conf.task_routes = {
    "src.tasks.process_video": {"queue": "video_tasks"},
}
