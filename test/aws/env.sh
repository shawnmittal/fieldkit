# Shared settings for the AWS test runs (sourced by the other scripts in this directory).
# Account/profile: see the operator's AWS notes; everything created here is tagged owner=claude.
# AWS_REGION picks the region (default us-east-2); each region's default VPC is used.
export AWS_PROFILE=${AWS_PROFILE:-stig-dev} AWS_REGION=${AWS_REGION:-us-east-2} AWS_PAGER=
KEY_NAME=claude-stig-dev                 # ed25519 key pair; private half in ~/.ssh/claude-stig-dev.pem
KEY_FILE=$HOME/.ssh/claude-stig-dev.pem
TAGS='{Key=owner,Value=claude},{Key=project,Value=fieldkit-test}'
SSH_OPTS="-o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$HOME/.ssh/known_hosts.gemma-test -o ServerAliveInterval=30 -i $KEY_FILE"
default_vpc() { aws ec2 describe-vpcs --filters Name=is-default,Values=true --query 'Vpcs[0].VpcId' --output text; }
