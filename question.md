Backend Engineering Challenge: Distributed Media Pipeline
1. The Scenario
Build a media processing engine that coordinates a distributed set of Worker Nodes to perform video operations via ffmpeg.
2. Functional Requirements
The system must support three types of jobs:
Overlay: Burn an .srt file into a video.
Transcode: Downscale a video to 480p.
Extract: Strip audio and encode it to a specific format (mp3).
3. General Requirements
API Gateway: A central entry point to submit jobs and check status.
Worker Pool: Specialized workers that can execute the ffmpeg tasks.
Containerization: The entire setup must be runnable via docker-compose.
Data Flow: A clear strategy for how video files are stored and accessed by different nodes. And a clear strategy for how client-side users will be able to wait for the output and then access the processed output once it completes (Client-side calling does not need extensive implementation, just demos where APIs can be called should be fine).

4. Additional Challenges
Elastic Orchestration: Workers may join or leave the network at any time. How does the Gateway dynamically discover and manage the workload across the pool?
Resiliency & Recovery: Video processing is heavy. If a worker node crashes or the process is killed mid-way, how does the system recover the job without manual intervention?

5. Additional Artifacts Required
Design Doc: A DESIGN.md explaining your architectural choices and trade-offs.
Operational & Scale Strategy: In your README.md, address how this system survives in a production environment:
Observability & Alerting:  How would you detect a "Zombied" worker or a stuck job in real-time? What kind of alerts would you setup on the overall system?
Scale: How would your design change if we moved from 10 jobs/hour to 10,000 jobs/hour?
Agentic orchestration: Include in your README.md how your system could evolve to handle agentic orchestration in the future. Let’s say we have n number of worker job types. But the user requests are not explicit commands but are text-based inputs (For eg. “trim this video from 10-30s and then burn subtitles on top of the trimmed output”). How will your API gateway orchestrate this kind of input to run across the worker jobs?

