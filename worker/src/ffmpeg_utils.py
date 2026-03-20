"""
FFmpeg Utilities — wrapper functions around subprocess for video processing.

Each function takes local file paths, runs the appropriate ffmpeg command,
and raises an exception if the process exits with a non-zero code.
"""

import subprocess
import logging

logger = logging.getLogger(__name__)


def overlay(input_path: str, srt_path: str, output_path: str):
    """
    Burn an .srt subtitle file into a video.
    Uses the 'subtitles' filter to hardcode subtitles onto the video stream.
    """
    cmd = [
        "ffmpeg", "-y",
        "-i", input_path,
        "-vf", f"subtitles={srt_path}",
        "-c:a", "copy",
        output_path,
    ]
    _run(cmd, "overlay")


def transcode(input_path: str, output_path: str):
    """
    Downscale a video to 480p resolution.
    Uses scale filter with -1 to maintain aspect ratio.
    """
    cmd = [
        "ffmpeg", "-y",
        "-i", input_path,
        "-vf", "scale=-2:480",
        "-c:a", "copy",
        output_path,
    ]
    _run(cmd, "transcode")


def extract_audio(input_path: str, output_path: str, audio_format: str = "mp3"):
    """
    Strip the video stream and extract audio only.
    Encodes the audio to the specified format (default: mp3).
    """
    codec_map = {
        "mp3": "libmp3lame",
        "aac": "aac",
        "wav": "pcm_s16le",
        "flac": "flac",
    }
    codec = codec_map.get(audio_format, "libmp3lame")

    cmd = [
        "ffmpeg", "-y",
        "-i", input_path,
        "-vn",                  # Remove video stream
        "-acodec", codec,
        output_path,
    ]
    _run(cmd, "extract_audio")


def _run(cmd: list, task_name: str):
    """Execute an FFmpeg command and handle errors."""
    logger.info(f"[{task_name}] Running: {' '.join(cmd)}")
    result = subprocess.run(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if result.returncode != 0:
        error_msg = result.stderr.decode("utf-8", errors="replace")
        logger.error(f"[{task_name}] FFmpeg failed:\n{error_msg}")
        raise RuntimeError(f"FFmpeg {task_name} failed: {error_msg[-500:]}")

    logger.info(f"[{task_name}] Completed successfully.")
