"""
Celery App — Worker-side Celery instance.

Configures:
  - RabbitMQ as the broker
  - acks_late = True → messages are acknowledged AFTER task completes,
    so if a worker crashes mid-task, RabbitMQ requeues the message.
  - task_reject_on_worker_lost = True → if the worker process is killed
    by the OS (OOM), the message is also requeued.
"""

import os
from celery import Celery

RABBITMQ_URL = os.environ["RABBITMQ_URL"]

celery_app = Celery(
    "video_tasks",
    broker=RABBITMQ_URL,
    include=["src.tasks"],
)

celery_app.conf.update(
    # Fault tolerance: acknowledge AFTER task finishes, not before
    task_acks_late=True,
    # If the worker process is killed (OOM), reject the message so it's requeued
    task_reject_on_worker_lost=True,
    # Prefetch 1 task at a time (since FFmpeg is CPU-heavy)
    worker_prefetch_multiplier=1,
    # Serialize task arguments as JSON
    task_serializer="json",
    accept_content=["json"],
)
