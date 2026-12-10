---
id: tool_descriptions.job_output
description: Description of the job_output tool schema
vars: []
---
Read the output of a background command started with exec and run_in_background, or list the background jobs of this session when id is omitted. Each result says whether the job is still running and gives next_offset; a call without offset continues after the output you already read. Use tail for the last lines only, and wait_seconds to wait for new output or for the job to exit.
