# Shared settings for the AWS test runs (sourced by the other scripts in this directory).
# Uses your AWS CLI credentials (set AWS_PROFILE to pick one). Everything created here is
# tagged owner=fieldkit-tests.
# AWS_REGION picks the region (default us-east-2); each region's default VPC is used.
export AWS_REGION=${AWS_REGION:-us-east-2} AWS_PAGER=
KEY_NAME=${KEY_NAME:-fieldkit-test}      # ed25519 key pair; private half in KEY_FILE
KEY_FILE=${KEY_FILE:-$HOME/.ssh/$KEY_NAME.pem}
TAGS='{Key=owner,Value=fieldkit-tests},{Key=project,Value=fieldkit-test}'
SSH_OPTS="-o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$HOME/.ssh/known_hosts.gemma-test -o ServerAliveInterval=30 -i $KEY_FILE"
default_vpc() { aws ec2 describe-vpcs --filters Name=is-default,Values=true --query 'Vpcs[0].VpcId' --output text; }
