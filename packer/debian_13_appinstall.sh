set -euo pipefail

# aws-marketplace-utilities commit (feature/debian-13); a SHA because raw.githubusercontent.com caches branch URLs
SCRIPT_VERSION=b4a52a6188a0e2cfdc87ff29c292e976a543d468
SCRIPT_PREINSTALL=debian_13_preinstall.sh
SCRIPT_POSTINSTALL=debian_13_postinstall.sh

# preinstall steps
curl -fO "https://raw.githubusercontent.com/ordinaryexperts/aws-marketplace-utilities/$SCRIPT_VERSION/packer_provisioning_scripts/$SCRIPT_PREINSTALL"
chmod +x "$SCRIPT_PREINSTALL"
./"$SCRIPT_PREINSTALL"
rm $SCRIPT_PREINSTALL

#
# Zulip configuration
#

ZULIP_VERSION=12.7

# configure CloudWatch Logs
cat <<EOF > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
{
  "agent": {
    "metrics_collection_interval": 60,
    "run_as_user": "root",
    "logfile": "/opt/aws/amazon-cloudwatch-agent/logs/amazon-cloudwatch-agent.log"
  },
  "metrics": {
    "metrics_collected": {
      "collectd": {
        "metrics_aggregation_interval": 60
      },
      "disk": {
        "measurement": ["used_percent"],
        "metrics_collection_interval": 60,
        "resources": ["*"]
      },
      "mem": {
        "measurement": ["mem_used_percent"],
        "metrics_collection_interval": 60
      }
    },
    "append_dimensions": {
      "ImageId": "\${aws:ImageId}",
      "InstanceId": "\${aws:InstanceId}",
      "InstanceType": "\${aws:InstanceType}",
      "AutoScalingGroupName": "\${aws:AutoScalingGroupName}"
    }
  },
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          {
            "file_path": "/opt/aws/amazon-cloudwatch-agent/logs/amazon-cloudwatch-agent.log",
            "log_group_name": "ASG_SYSTEM_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/opt/aws/amazon-cloudwatch-agent/logs/amazon-cloudwatch-agent.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/dpkg.log",
            "log_group_name": "ASG_SYSTEM_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/var/log/dpkg.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/apt/history.log",
            "log_group_name": "ASG_SYSTEM_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/var/log/apt/history.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/cloud-init.log",
            "log_group_name": "ASG_SYSTEM_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/var/log/cloud-init.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/cloud-init-output.log",
            "log_group_name": "ASG_SYSTEM_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/var/log/cloud-init-output.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/auth.log",
            "log_group_name": "ASG_SYSTEM_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/var/log/auth.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/syslog",
            "log_group_name": "ASG_SYSTEM_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/var/log/syslog",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/amazon/ssm/amazon-ssm-agent.log",
            "log_group_name": "ASG_SYSTEM_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/var/log/amazon/ssm/amazon-ssm-agent.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/amazon/ssm/errors.log",
            "log_group_name": "ASG_SYSTEM_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/var/log/amazon/ssm/errors.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/nginx/access.log",
            "log_group_name": "ASG_APP_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/var/log/nginx/access.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/nginx/error.log",
            "log_group_name": "ASG_APP_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/var/log/nginx/error.log",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/zulip/*.log",
            "log_group_name": "ASG_APP_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/var/log/zulip/all-logs",
            "timezone": "UTC"
          },
          {
            "file_path": "/var/log/mail.log",
            "log_group_name": "ASG_APP_LOG_GROUP_PLACEHOLDER",
            "log_stream_name": "{instance_id}-/var/log/mail.log",
            "timezone": "UTC"
          }
        ]
      }
    },
    "log_stream_name": "{instance_id}"
  }
}
EOF

# Dependencies
apt-get update && apt-get install -y gettext memcached

# Download & unpack Zulip files
mkdir -p /root/zulipfiles
cd /root/zulipfiles

# from a release
wget https://github.com/zulip/zulip/releases/download/$ZULIP_VERSION/zulip-server-$ZULIP_VERSION.tar.gz
tar -xf zulip-server-$ZULIP_VERSION.tar.gz

# OR

# latest from git
# git clone https://github.com/zulip/zulip.git zulip-server-$ZULIP_VERSION

# front-end install
PUPPET_CLASSES='zulip::profile::app_frontend, zulip::local_mailserver, zulip::process_fts_updates' ./zulip-server-$ZULIP_VERSION/scripts/setup/install --self-signed-cert --no-init-db
rm -f /etc/ssl/certs/ssl-cert-snakeoil.pem
rm -rf /var/log/zulip/*
rm -f /etc/zulip/zulip-secrets.conf

apt-get -y install python3-boto3
cat <<EOF > /root/check-secrets.py
#!/usr/bin/env python3

import boto3
import json
import subprocess
import sys
import uuid

region_name = sys.argv[1]
secret_name = sys.argv[2]

client = boto3.client("secretsmanager", region_name=region_name)
response = client.list_secrets(
  Filters=[{"Key": "name", "Values": [secret_name]}]
)
arn = response["SecretList"][0]["ARN"]
response = client.get_secret_value(
  SecretId=arn
)
current_secret = json.loads(response["SecretString"])
needs_update = False

NEEDED_SECRETS_WITH_SIMILAR_REQUIREMENTS = [
    "avatar_salt",
    "camo_key",
    "shared_secret",
    "zulip_org_key"
]
for secret in NEEDED_SECRETS_WITH_SIMILAR_REQUIREMENTS:
  if not secret in current_secret:
    needs_update = True
    cmd = "random_value=\$(seed=\$(date +%s%N); tr -dc '[:alnum:]' < /dev/urandom | head -c 32; echo \$seed | sha256sum | awk '{print substr(\$1, 1, 32)}'); echo \$random_value"
    output = subprocess.run(cmd, stdout=subprocess.PIPE, shell=True).stdout.decode('utf-8').strip()
    current_secret[secret] = output
if not 'secret_key' in current_secret:
    needs_update = True
    cmd = "random_value=\$(seed=\$(date +%s%N); tr -dc 'abcdefghijklmnopqrstuvwxyz0123456789!@#$%^&*(-_=+)' < /dev/urandom | head -c 25; echo \$seed | sha256sum | awk '{print substr(\$1, 1, 25)}'); echo \$random_value"
    output = subprocess.run(cmd, stdout=subprocess.PIPE, shell=True).stdout.decode('utf-8').strip()
    current_secret['secret_key'] = output
if not 'zulip_org_id' in current_secret:
    needs_update = True
    current_secret['zulip_org_id'] = str(uuid.uuid4())

if needs_update:
  client.update_secret(
    SecretId=arn,
    SecretString=json.dumps(current_secret)
  )
else:
  print('Secrets already generated - no action needed.')
EOF
chown root:root /root/check-secrets.py
chmod 744 /root/check-secrets.py

# download RDS pem cert
mkdir -p /home/zulip/.postgresql
wget -O /home/zulip/.postgresql/root.crt https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem
chown zulip:zulip /home/zulip/.postgresql/root.crt
chmod 600 /home/zulip/.postgresql/root.crt

# turn off supervisor - will re-enable at first boot
systemctl stop supervisor
systemctl disable supervisor

# clean out logs
rm -rf /var/log/zulip/*

# Remove virtualenv. Zulip's installer apt-installs it (VENV_DEPENDENCIES in
# scripts/lib/setup_venv.py), but the production venv is built with uv, so it is
# not used at runtime. It drags in python3-filelock 3.18.0, which Debian marks
# vulnerable to CVE-2026-112940 with no trixie fix (fails the AMI scan gate).
# Zulip's in-place upgrade reinstalls it; that is harmless.
apt-get -y purge virtualenv python3-virtualenv
# Only autoremove if the orphans are just virtualenv's own deps. Otherwise remove
# just those and leave the rest to the shared postinstall's autoremove. On Debian 13
# the "otherwise" branch is the normal one: the awscli deps orphaned when the
# shared preinstall purges awscli are still pending at this point.
VIRTUALENV_DEPS_RE='python3-(distlib|filelock|platformdirs)'
ORPHANS=$(apt-get -s autoremove | awk '/^Remv /{print $2}')
UNEXPECTED=$(echo "$ORPHANS" | grep -vxE "$VIRTUALENV_DEPS_RE" | grep -v '^$' || true)
if [ -z "$UNEXPECTED" ]; then
    apt-get -y autoremove
else
    echo "autoremove would also remove: $UNEXPECTED -- purging only virtualenv's orphaned deps"
    EXPECTED=$(echo "$ORPHANS" | grep -xE "$VIRTUALENV_DEPS_RE" || true)
    if [ -n "$EXPECTED" ]; then
        apt-get -y purge $EXPECTED
    fi
fi
if dpkg-query -W -f='${db:Status-Abbrev}' python3-filelock 2>/dev/null | grep -q '^ii'; then
    echo "WARNING: python3-filelock is still installed (needed by: $(apt-cache rdepends --installed python3-filelock | tail -n +3 | xargs))"
fi

# post install steps
curl -fO "https://raw.githubusercontent.com/ordinaryexperts/aws-marketplace-utilities/$SCRIPT_VERSION/packer_provisioning_scripts/$SCRIPT_POSTINSTALL"
chmod +x "$SCRIPT_POSTINSTALL"
./"$SCRIPT_POSTINSTALL"
rm $SCRIPT_POSTINSTALL
