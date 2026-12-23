#!/usr/bin/env bash
# Prepare a GPU test instance started by gpu-try.sh and run the host check on it offline.
#   gpu-run.sh REGION INSTANCE_ID RESULTS_NAME
# The bundle and the test scripts are pulled from the CPU test instance (tag Name=gemma-test-cpu
# in us-east-2, where a verified copy sits in /data): over the private network in the same
# region, over its public address from another region (a temporary rule lets this one instance
# in). Then the instance loses its outbound network and test/host-check.sh runs there; output
# and details land in work/aws-results/RESULTS_NAME/. The instance is left running: terminate it
# yourself as soon as you have what you need.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); region=$1 iid=$2 name=$3
out=$here/../../work/aws-results/$name; mkdir -p "$out"
export AWS_REGION=us-east-2; . "$here/env.sh"
read -r src_priv src_pub <<< "$(aws ec2 describe-instances --filters Name=tag:Name,Values=gemma-test-cpu Name=instance-state-name,Values=running \
  --query 'Reservations[0].Instances[0].[PrivateIpAddress,PublicIpAddress]' --output text)"
src_sg=$("$here/sg.sh" airgap)
export AWS_REGION=$region
ip=$(aws ec2 describe-instances --instance-ids "$iid" --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
airgap=$("$here/sg.sh" airgap)
revoke=0
trap '[ "$revoke" = 1 ] && AWS_REGION=us-east-2 aws ec2 revoke-security-group-ingress --group-id "$src_sg" --ip-permissions "IpProtocol=tcp,FromPort=22,ToPort=22,IpRanges=[{CidrIp=$ip/32}]" > /dev/null 2>&1 || true' EXIT
if [ "$region" = us-east-2 ]; then src=$src_priv; else
  src=$src_pub
  AWS_REGION=us-east-2 aws ec2 authorize-security-group-ingress --group-id "$src_sg" --ip-permissions "IpProtocol=tcp,FromPort=22,ToPort=22,IpRanges=[{CidrIp=$ip/32,Description=gemma-test-gpu}]" > /dev/null 2>&1 || true
  revoke=1
fi
echo "GPU instance $iid at $ip ($region), bundle source $src"
for i in $(seq 60); do ssh $SSH_OPTS ubuntu@"$ip" true 2>/dev/null && break; timeout 10 tail -f /dev/null || true; done

ssh $SSH_OPTS ubuntu@"$ip" 'set -e
  for i in $(seq 30); do nvidia-smi -L > /dev/null 2>&1 && break; sleep 5; done
  nvidia-smi --query-gpu=index,name,driver_version,memory.total --format=csv
  if ! mountpoint -q /data; then
    for d in $(lsblk -dno NAME,MODEL | awk "/Elastic Block Store/ { print \$1 }"); do [ "$(lsblk -n /dev/$d | wc -l)" = 1 ] && disk=/dev/$d; done
    sudo mkfs.ext4 -q -E lazy_itable_init=1 "$disk" && sudo mkdir -p /data && sudo mount -o noatime "$disk" /data && sudo chown ubuntu: /data
  fi; df -h /data | tail -1'

t0=$(date +%s)
ssh-agent bash -c "ssh-add -q '$KEY_FILE' && ssh -A $SSH_OPTS ubuntu@$ip '
  set -e; r() { rsync -a -e \"ssh -o StrictHostKeyChecking=accept-new -o Compression=no\" \"\$@\"; }
  mkdir -p /data/fieldkit/models
  r rocky@$src:/data/fieldkit/models/gemma-4-26b /data/fieldkit/models/ & a=\$!
  r rocky@$src:/data/fieldkit/models/inkling-2-mini /data/fieldkit/models/ & b=\$!
  r --exclude state --exclude /fieldkit/models/gemma-4-26b --exclude /fieldkit/models/inkling-2-mini rocky@$src:/data/fieldkit /data/
  r rocky@$src:/data/test /data/
  wait \$a; wait \$b; du -sh /data/fieldkit | cut -f1'"
echo "copied in $(( $(date +%s) - t0 )) s"
[ "$region" = us-east-2 ] || { AWS_REGION=us-east-2 aws ec2 revoke-security-group-ingress --group-id "$src_sg" --ip-permissions "IpProtocol=tcp,FromPort=22,ToPort=22,IpRanges=[{CidrIp=$ip/32}]" > /dev/null; revoke=0; }

aws ec2 modify-instance-attribute --instance-id "$iid" --groups "$airgap"
ssh $SSH_OPTS ubuntu@"$ip" 'curl -sS -m 6 -o /dev/null https://checkip.amazonaws.com 2>&1 | head -1; curl -s -m 6 -o /dev/null https://checkip.amazonaws.com && echo "STILL ONLINE" || echo "outbound network: cut"
  cd /data && nohup setsid bash /data/test/host-check.sh /data/fieldkit /data/results > /data/host-check.log 2>&1 < /dev/null & echo "host check started"'
while :; do rc=0; ssh $SSH_OPTS ubuntu@"$ip" 'pgrep -f "[h]ost-check.sh" > /dev/null' || rc=$?; [ $rc = 1 ] && break; timeout 20 tail -f /dev/null || true; done
rsync -a -e "ssh $SSH_OPTS" ubuntu@"$ip":/data/host-check.log ubuntu@"$ip":/data/results "$out"/
echo "finished after $(( $(date +%s) - t0 )) s; results in $out"; tail -3 "$out/host-check.log"
