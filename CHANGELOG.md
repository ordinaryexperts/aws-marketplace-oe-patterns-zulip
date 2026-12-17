# Unreleased

# 2.2.0

* Base image is now Debian 13 (trixie) instead of Ubuntu 24.04: Debian provides free security updates for the full package set
* The default SSH user is now `admin` (was `ubuntu`)
* Upgrade Zulip from 12.1 to 12.7
  * Security: 12.5 fixes arbitrary file read/append/delete on local-disk upload storage, which this pattern uses (GHSA-f7qf-999g-f6h9), and cross-organization file access via resumable uploads (GHSA-6c7c-7xjc-qm48). 12.6 fixes unauthenticated file deletion (GHSA-m6r3-3498-4vwm), Camo proxy bypasses, stale file access after message edits, and OIDC logins accepting unverified emails. 12.7 replaces `orjson` with `meteorjson` for several heap buffer overflow CVEs.
  * Database migrations run at boot via `initialize-database` (`manage.py migrate`) as before.
* Remove the dead postfix configuration from `user_data.sh`. Since Zulip 10, the `zulip::local_mailserver` Puppet class removes postfix and runs Zulip's own SMTP server (`zulip-email-server`) for the incoming email gateway, so the postfix `sed` edits failed on every boot. The snakeoil certificate that server uses for STARTTLS is still regenerated per instance.
* Upgrade oe-patterns-cdk-common 4.5.2 -> 4.8.0: Aurora PostgreSQL 15.13 -> 15.19 (15.13 reaches end of standard support 2026-12-31). The stack update upgrades the cluster in place; the database is offline for a few minutes, so run it in a maintenance window.
* Fix a first-boot race where `REDIS_HOST` could be empty: CloudFormation can create the launch template before the ElastiCache cluster has an endpoint. The instance now looks the endpoint up at boot (cdk-common's `wait_for_endpoint_user_data()`, waiting up to 5 minutes) and also sets `REDIS_PORT`. The ASG creation timeout goes from 30 to 35 minutes to cover the wait.
* Fix the NLB HTTPS (443) target group health check: it now health-checks the ALB over HTTPS (`/elb-check`), so it reports healthy instead of relying on fail-open routing. Applies when `EnableIncomingEmail` is `true` (the default).
* Add CDK unit tests (`make test-unit`)
* devenv 2.8.3 -> 2.8.7
* Bump versioned AMI parameter to `AsgAmiIdv220`

# 2.1.1

* Bump default/minimum `AsgInstanceType` from `t3.medium` to `t3.large`; `t3.medium` reliably OOM-crash-loops under Zulip's worker processes (uwsgi, Tornado, ~15 queue workers), so `medium` is now excluded alongside `nano`/`micro`/`small`
* Bump versioned AMI parameter to `AsgAmiIdv211` (AMI unchanged from 2.1.0)

# 2.1.0

* Upgrade to Zulip version 12.1
* Bump versioned AMI parameter to `AsgAmiIdv210`
* Fix `docker-compose.yml` not forwarding `TEST_BASE_URL`/`TEST_STACK_NAME` into the devenv container, so `test/integration` overrides documented in its README actually work

# 2.0.0

* Upgrade to Zulip version 12.0
* Bump versioned AMI parameter to `AsgAmiIdv200`
* Add `test/integration/` pytest suite (health + SSM-driven realm bootstrap + REST API workflow)
* Bump `common.mk` pin to 1.9.4
* Rebrand AWS Marketplace listing to "Zulip on AWS by FOSSonCloud" with new FOSSonCloud logo
* Flatten Marketplace pricing to $0.02/hr across all instance dimensions

# 1.3.0

* Upgrade base OS to Ubuntu 24.04
* Upgrade to Zulip version 11.6
* Upgrade to OE Common Constructs 4.5.1
* Upgrade to CDK 2.225.0
* Upgrade to OE Utilities 1.9.2
* Upgrade to OE devenv 2.8.3
* Adopt versioned AMI parameter (`AsgAmiIdv130`)

# 1.2.0

* Add LICENSE file
* Upgrade to Zulip version 9.4
* Upgrade to OE Common Constructs 4.1.9
* Upgrade to CDK 2.120.0
* Upgrade to OE Utilities 1.6.0
* Upgrade to OE devenv 2.5.3
* Add TaskCat test
* Add GitHub Actions for TaskCat

# 1.1.0

* Fix issue with ALB when no existing VPC given
* Fix issue with avatar bucket when provided
* Upgrade to Zulip version 7.5

# 1.0.0

* GIPHY integration
* Zulip push notification integration
* Fix full text search
* Fix issue with NLB dependency during deletion
* Initial development
