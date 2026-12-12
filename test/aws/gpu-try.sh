#!/usr/bin/env bash
# Try to get one GPU instance, zone by zone and region by region, and stop at the first success.
#   gpu-try.sh HOURS "TYPE ..." REGION...        e.g.  gpu-try.sh 1 "p5en.48xlarge p5e.48xlarge" us-east-1 us-west-2
# Uses the newest AWS Deep Learning Base GPU image (Ubuntu 24.04, NVIDIA driver preinstalled),
# on-demand (MARKET=spot for spot), with outbound internet for set-up (remove the set-up group
# before the offline run). Prints "LAUNCHED region zone type instance-id" or the refusals.
set -uo pipefail
here=$(dirname "$0"); hours=$1 types=$2; shift 2
for region in "$@"; do
  export AWS_REGION=$region; . "$here/env.sh"
  ami=$(aws ec2 describe-images --owners amazon --filters "Name=name,Values=Deep Learning Base OSS Nvidia Driver GPU AMI (Ubuntu 24.04)*" Name=architecture,Values=x86_64 \
        --query 'reverse(sort_by(Images,&CreationDate))[0].ImageId' --output text)
  for type in $types; do
    zones=$(aws ec2 describe-instance-type-offerings --location-type availability-zone --filters "Name=instance-type,Values=$type" --query 'InstanceTypeOfferings[].Location' --output text)
    for zone in $zones; do
      subnet=$(aws ec2 describe-subnets --filters Name=default-for-az,Values=true "Name=availability-zone,Values=$zone" --query 'Subnets[0].SubnetId' --output text)
      [ "$subnet" = None ] && continue
      if out=$(SUBNET=$subnet ROOT_GB=100 "$here/launch.sh" gemma-test-gpu "$ami" "$type" "$hours" online ${MARKET:-} 2>&1); then
        echo "LAUNCHED $region $zone $type $out"; exit 0
      fi
      echo "$region $zone $type: $(echo "$out" | grep -o '([A-Za-z.]*)' | head -1) $(echo "$out" | tail -1 | sed 's/.*operation[^:]*: //' | cut -c1-110)"
    done
  done
done
exit 1
