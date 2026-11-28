# ADR 0001: Hetzner VPS for the always-on core, AWS for on-demand services

- **Status:** accepted, 2026-11-28

## Context
Jarvis must run 24/7 with no laptop, and must be reachable from a phone without a VPN. The budget is $5–10 a month. A second goal is hands-on AWS experience: IAM, serverless, Bedrock and AgentCore.

## Decision
- **Hetzner ARM VPS (CAX11, then CAX21)** runs the always-on containers.
- **Cloudflare Tunnel + Access** is the edge, so the server opens no inbound ports.
- **AWS** provides only pay-per-use services: SSM, S3, SQS, Lambda, EventBridge, Bedrock and AgentCore.

## Rejected
- **Always-on EC2 or Lightsail:** about 3x the cost for the same box.
- **NAT Gateway:** about $32 a month.
- **ALB:** about $16 a month or more.
- **EKS:** the control plane alone is $73 a month.
- **Secrets Manager:** $0.40 per secret. SSM SecureString is free at this scale.
