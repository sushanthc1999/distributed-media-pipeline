-- ============================================
-- Distributed Media Pipeline — Database Schema
-- ============================================

CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

CREATE TABLE jobs (
    id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    type            VARCHAR(50)  NOT NULL CHECK (type IN ('overlay', 'transcode', 'extract')),
    status          VARCHAR(50)  NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING', 'PROCESSING', 'COMPLETED', 'FAILED')),
    input_key       TEXT NOT NULL,            -- S3 key for input file (e.g. uploads/video.mp4)
    srt_key         TEXT,                     -- S3 key for .srt file (only for overlay jobs)
    output_key      TEXT,                     -- S3 key for processed output
    output_format   VARCHAR(50),             -- e.g. 'mp3' for extract jobs
    error_message   TEXT,
    created_at      TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at      TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Index for polling by status (used by monitoring / zombie detection)
CREATE INDEX idx_jobs_status ON jobs(status);
CREATE INDEX idx_jobs_updated_at ON jobs(updated_at);
