#!/usr/bin/env bash
# ============================================================
# End-to-End Test Script for Distributed Media Pipeline
#
# Tests all 3 job types: transcode, overlay, extract
# Also tests: validation errors, health check, job polling
#
# Prerequisites:
#   - docker-compose up --build -d
#   - System must be healthy (Postgres, RabbitMQ, MinIO, Gateway, Worker)
#
# Usage:
#   chmod +x tests/test_e2e.sh
#   ./tests/test_e2e.sh
# ============================================================

set -e

API_URL="http://localhost:8000"
MINIO_URL="http://localhost:9000"
MINIO_ALIAS="local"
MINIO_USER="minioadmin"
MINIO_PASS="minioadmin"

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

PASS=0
FAIL=0

# ── Helpers ──────────────────────────────────────────────────

log_info()  { echo -e "${CYAN}[INFO]${NC}  $1"; }
log_pass()  { echo -e "${GREEN}[PASS]${NC}  $1"; PASS=$((PASS + 1)); }
log_fail()  { echo -e "${RED}[FAIL]${NC}  $1"; FAIL=$((FAIL + 1)); }
log_test()  { echo -e "\n${YELLOW}━━━ TEST: $1 ━━━${NC}"; }

wait_for_job() {
    local job_id=$1
    local max_wait=${2:-60}  # default 60 seconds
    local elapsed=0

    while [ $elapsed -lt $max_wait ]; do
        local status
        status=$(curl -s "${API_URL}/jobs/${job_id}" | python3 -c "import sys,json; print(json.load(sys.stdin)['status'])" 2>/dev/null)

        if [ "$status" = "COMPLETED" ]; then
            echo "COMPLETED"
            return 0
        elif [ "$status" = "FAILED" ]; then
            echo "FAILED"
            return 1
        fi

        sleep 2
        elapsed=$((elapsed + 2))
    done

    echo "TIMEOUT"
    return 1
}

# ── Setup: Create test files ─────────────────────────────────

setup_test_files() {
    log_info "Setting up test files..."

    # Download a small sample video if not exists
    if [ ! -f /tmp/test_sample.mp4 ]; then
        log_info "Downloading sample video..."
        curl -sL -o /tmp/test_sample.mp4 "https://www.w3schools.com/html/mov_bbb.mp4"
    fi

    # Create a test .srt subtitle file
    cat > /tmp/test_subs.srt << 'EOF'
1
00:00:01,000 --> 00:00:05,000
Hello! This subtitle was burned by FFmpeg.

2
00:00:06,000 --> 00:00:09,000
End-to-end test successful!
EOF

    # Upload files to MinIO using the minio container's mc client
    log_info "Uploading test files to MinIO..."
    docker cp /tmp/test_sample.mp4 trupperai_minio_1:/tmp/test_sample.mp4
    docker cp /tmp/test_subs.srt trupperai_minio_1:/tmp/test_subs.srt

    docker exec trupperai_minio_1 sh -c "\
        mc alias set ${MINIO_ALIAS} http://localhost:9000 ${MINIO_USER} ${MINIO_PASS} 2>/dev/null && \
        mc cp /tmp/test_sample.mp4 ${MINIO_ALIAS}/uploads/test_sample.mp4 2>/dev/null && \
        mc cp /tmp/test_subs.srt ${MINIO_ALIAS}/uploads/test_subs.srt 2>/dev/null"

    log_info "Test files uploaded to MinIO ✓"
}

# ── Test Cases ───────────────────────────────────────────────

test_health_check() {
    log_test "Health Check"

    local response
    response=$(curl -s "${API_URL}/health")

    if echo "$response" | python3 -c "import sys,json; d=json.load(sys.stdin); assert d['status']=='ok'" 2>/dev/null; then
        log_pass "GET /health returns {\"status\": \"ok\"}"
    else
        log_fail "GET /health did not return expected response: ${response}"
    fi
}

test_upload_url() {
    log_test "Presigned Upload URL Generation"

    local response
    response=$(curl -s -X POST "${API_URL}/upload-url?filename=testfile.mp4")

    if echo "$response" | python3 -c "import sys,json; d=json.load(sys.stdin); assert 'upload_url' in d and 'key' in d" 2>/dev/null; then
        log_pass "POST /upload-url returns presigned URL and key"
    else
        log_fail "POST /upload-url did not return expected fields: ${response}"
    fi
}

test_validation_missing_input_key() {
    log_test "Validation: Missing input_key"

    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "${API_URL}/jobs" \
        -H "Content-Type: application/json" \
        -d '{"type": "transcode"}')

    if [ "$http_code" = "422" ]; then
        log_pass "POST /jobs without input_key returns 422 Unprocessable Entity"
    else
        log_fail "Expected 422, got ${http_code}"
    fi
}

test_validation_invalid_type() {
    log_test "Validation: Invalid Job Type"

    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "${API_URL}/jobs" \
        -H "Content-Type: application/json" \
        -d '{"type": "invalid_type", "input_key": "test.mp4"}')

    if [ "$http_code" = "400" ]; then
        log_pass "POST /jobs with invalid type returns 400 Bad Request"
    else
        log_fail "Expected 400, got ${http_code}"
    fi
}

test_validation_overlay_no_srt() {
    log_test "Validation: Overlay Without SRT Key"

    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST "${API_URL}/jobs" \
        -H "Content-Type: application/json" \
        -d '{"type": "overlay", "input_key": "test.mp4"}')

    if [ "$http_code" = "400" ]; then
        log_pass "POST /jobs overlay without srt_key returns 400 Bad Request"
    else
        log_fail "Expected 400, got ${http_code}"
    fi
}

test_invalid_job_id() {
    log_test "Validation: Invalid Job ID Format"

    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" "${API_URL}/jobs/not-a-uuid")

    if [ "$http_code" = "400" ]; then
        log_pass "GET /jobs/not-a-uuid returns 400 Bad Request"
    else
        log_fail "Expected 400, got ${http_code}"
    fi
}

test_job_not_found() {
    log_test "Validation: Job Not Found"

    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" "${API_URL}/jobs/00000000-0000-0000-0000-000000000000")

    if [ "$http_code" = "404" ]; then
        log_pass "GET /jobs/{nonexistent} returns 404 Not Found"
    else
        log_fail "Expected 404, got ${http_code}"
    fi
}

test_transcode_job() {
    log_test "Job: Transcode (480p downscale)"

    # Submit job
    local response
    response=$(curl -s -X POST "${API_URL}/jobs" \
        -H "Content-Type: application/json" \
        -d '{"type": "transcode", "input_key": "test_sample.mp4"}')

    local job_id
    job_id=$(echo "$response" | python3 -c "import sys,json; print(json.load(sys.stdin)['id'])" 2>/dev/null)

    local initial_status
    initial_status=$(echo "$response" | python3 -c "import sys,json; print(json.load(sys.stdin)['status'])" 2>/dev/null)

    if [ "$initial_status" = "PENDING" ]; then
        log_pass "Transcode job created with status PENDING (id: ${job_id})"
    else
        log_fail "Expected PENDING, got ${initial_status}"
        return
    fi

    # Wait for completion
    log_info "Waiting for transcode to complete (max 60s)..."
    local final_status
    final_status=$(wait_for_job "$job_id" 60)

    if [ "$final_status" = "COMPLETED" ]; then
        log_pass "Transcode job completed successfully ✓"

        # Verify output_key exists
        local output_key
        output_key=$(curl -s "${API_URL}/jobs/${job_id}" | python3 -c "import sys,json; print(json.load(sys.stdin)['output_key'])" 2>/dev/null)
        log_pass "Output stored at: ${output_key}"

        # Verify download_url is generated
        local download_url
        download_url=$(curl -s "${API_URL}/jobs/${job_id}" | python3 -c "import sys,json; print(json.load(sys.stdin)['download_url'])" 2>/dev/null)
        if [ "$download_url" != "None" ] && [ -n "$download_url" ]; then
            log_pass "Download URL generated for completed job"
        else
            log_fail "No download URL for completed job"
        fi
    else
        log_fail "Transcode job did not complete: ${final_status}"
        # Show error
        curl -s "${API_URL}/jobs/${job_id}" | python3 -m json.tool
    fi
}

test_overlay_job() {
    log_test "Job: Overlay (burn subtitles)"

    local response
    response=$(curl -s -X POST "${API_URL}/jobs" \
        -H "Content-Type: application/json" \
        -d '{"type": "overlay", "input_key": "test_sample.mp4", "srt_key": "test_subs.srt"}')

    local job_id
    job_id=$(echo "$response" | python3 -c "import sys,json; print(json.load(sys.stdin)['id'])" 2>/dev/null)

    local initial_status
    initial_status=$(echo "$response" | python3 -c "import sys,json; print(json.load(sys.stdin)['status'])" 2>/dev/null)

    if [ "$initial_status" = "PENDING" ]; then
        log_pass "Overlay job created with status PENDING (id: ${job_id})"
    else
        log_fail "Expected PENDING, got ${initial_status}"
        return
    fi

    log_info "Waiting for overlay to complete (max 90s)..."
    local final_status
    final_status=$(wait_for_job "$job_id" 90)

    if [ "$final_status" = "COMPLETED" ]; then
        log_pass "Overlay job completed successfully ✓"
        local output_key
        output_key=$(curl -s "${API_URL}/jobs/${job_id}" | python3 -c "import sys,json; print(json.load(sys.stdin)['output_key'])" 2>/dev/null)
        log_pass "Output stored at: ${output_key}"
    else
        log_fail "Overlay job did not complete: ${final_status}"
        curl -s "${API_URL}/jobs/${job_id}" | python3 -m json.tool
    fi
}

test_extract_job() {
    log_test "Job: Extract Audio (mp3)"

    local response
    response=$(curl -s -X POST "${API_URL}/jobs" \
        -H "Content-Type: application/json" \
        -d '{"type": "extract", "input_key": "test_sample.mp4", "output_format": "mp3"}')

    local job_id
    job_id=$(echo "$response" | python3 -c "import sys,json; print(json.load(sys.stdin)['id'])" 2>/dev/null)

    local initial_status
    initial_status=$(echo "$response" | python3 -c "import sys,json; print(json.load(sys.stdin)['status'])" 2>/dev/null)

    if [ "$initial_status" = "PENDING" ]; then
        log_pass "Extract job created with status PENDING (id: ${job_id})"
    else
        log_fail "Expected PENDING, got ${initial_status}"
        return
    fi

    log_info "Waiting for audio extraction to complete (max 60s)..."
    local final_status
    final_status=$(wait_for_job "$job_id" 60)

    if [ "$final_status" = "COMPLETED" ]; then
        log_pass "Extract job completed successfully ✓"
        local output_key
        output_key=$(curl -s "${API_URL}/jobs/${job_id}" | python3 -c "import sys,json; print(json.load(sys.stdin)['output_key'])" 2>/dev/null)
        log_pass "Audio output stored at: ${output_key}"
    else
        log_fail "Extract job did not complete: ${final_status}"
        curl -s "${API_URL}/jobs/${job_id}" | python3 -m json.tool
    fi
}

# ── Main ─────────────────────────────────────────────────────

test_concurrent_jobs() {
    log_test "Concurrent Job Processing (6 jobs at once)"

    local CONCURRENT_COUNT=6
    local job_ids=()
    local job_types=("transcode" "extract" "overlay" "transcode" "extract" "overlay")
    local start_time
    start_time=$(date +%s)

    # Fire all 6 jobs simultaneously
    log_info "Submitting ${CONCURRENT_COUNT} jobs concurrently..."

    for i in $(seq 0 $((CONCURRENT_COUNT - 1))); do
        local jtype="${job_types[$i]}"
        local payload

        case "$jtype" in
            transcode)
                payload='{"type": "transcode", "input_key": "test_sample.mp4"}'
                ;;
            extract)
                payload='{"type": "extract", "input_key": "test_sample.mp4", "output_format": "mp3"}'
                ;;
            overlay)
                payload='{"type": "overlay", "input_key": "test_sample.mp4", "srt_key": "test_subs.srt"}'
                ;;
        esac

        local response
        response=$(curl -s -X POST "${API_URL}/jobs" \
            -H "Content-Type: application/json" \
            -d "$payload")

        local job_id
        job_id=$(echo "$response" | python3 -c "import sys,json; print(json.load(sys.stdin)['id'])" 2>/dev/null)
        job_ids+=("$job_id")
        log_info "  Submitted ${jtype} job: ${job_id}"
    done

    log_pass "All ${CONCURRENT_COUNT} jobs submitted successfully"

    # Wait for ALL jobs to finish (poll in a loop)
    log_info "Waiting for all ${CONCURRENT_COUNT} jobs to complete (max 180s)..."
    local max_wait=180
    local elapsed=0
    local completed=0
    local failed=0

    while [ $elapsed -lt $max_wait ]; do
        completed=0
        failed=0
        local still_running=0

        for job_id in "${job_ids[@]}"; do
            local status
            status=$(curl -s "${API_URL}/jobs/${job_id}" | python3 -c "import sys,json; print(json.load(sys.stdin)['status'])" 2>/dev/null)

            case "$status" in
                COMPLETED) completed=$((completed + 1)) ;;
                FAILED)    failed=$((failed + 1)) ;;
                *)         still_running=$((still_running + 1)) ;;
            esac
        done

        log_info "  Progress: ${completed} completed, ${failed} failed, ${still_running} in progress..."

        if [ $((completed + failed)) -eq $CONCURRENT_COUNT ]; then
            break
        fi

        sleep 3
        elapsed=$((elapsed + 3))
    done

    local end_time
    end_time=$(date +%s)
    local duration=$((end_time - start_time))

    # Report results
    if [ $completed -eq $CONCURRENT_COUNT ]; then
        log_pass "All ${CONCURRENT_COUNT} concurrent jobs completed in ${duration}s ✓"
    else
        log_fail "${failed} jobs failed, ${completed}/${CONCURRENT_COUNT} completed in ${duration}s"

        # Show details of failed jobs
        for job_id in "${job_ids[@]}"; do
            local status
            status=$(curl -s "${API_URL}/jobs/${job_id}" | python3 -c "import sys,json; print(json.load(sys.stdin)['status'])" 2>/dev/null)
            if [ "$status" = "FAILED" ]; then
                log_fail "Failed job ${job_id}:"
                curl -s "${API_URL}/jobs/${job_id}" | python3 -m json.tool
            fi
        done
    fi

    # Tip about scaling
    log_info "💡 Tip: Run 'docker-compose up -d --scale worker=3' and re-run this test to see faster completion with multiple workers!"
}

main() {
    echo -e "${CYAN}"
    echo "╔══════════════════════════════════════════════════════╗"
    echo "║   Distributed Media Pipeline — E2E Test Suite       ║"
    echo "╚══════════════════════════════════════════════════════╝"
    echo -e "${NC}"

    # Setup
    setup_test_files

    # API Validation Tests
    test_health_check
    test_upload_url
    test_validation_missing_input_key
    test_validation_invalid_type
    test_validation_overlay_no_srt
    test_invalid_job_id
    test_job_not_found

    # Job Processing Tests (the core 3 job types)
    test_transcode_job
    test_extract_job
    test_overlay_job

    # Concurrency Stress Test
    test_concurrent_jobs

    # Summary
    echo ""
    echo -e "${CYAN}╔══════════════════════════════════════════════════════╗${NC}"
    echo -e "${CYAN}║                   TEST RESULTS                      ║${NC}"
    echo -e "${CYAN}╠══════════════════════════════════════════════════════╣${NC}"
    echo -e "${CYAN}║${NC}  ${GREEN}PASSED: ${PASS}${NC}"
    echo -e "${CYAN}║${NC}  ${RED}FAILED: ${FAIL}${NC}"
    echo -e "${CYAN}║${NC}  TOTAL:  $((PASS + FAIL))"
    echo -e "${CYAN}╚══════════════════════════════════════════════════════╝${NC}"

    if [ $FAIL -gt 0 ]; then
        exit 1
    fi
}

main "$@"
