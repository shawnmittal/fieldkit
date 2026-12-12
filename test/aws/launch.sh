#!/usr/bin/env bash
# Launch one test instance and print its id.
#   launch.sh NAME AMI TYPE HOURS [spot] [online]
# NAME   tag and hostname hint            AMI/TYPE  image and instance type
# HOURS  the instance powers itself off (= terminates) after this long, whatever else happens
# spot   request a one-time spot instance instead of on-demand
# online also attach the set-up group (outbound internet), to be removed before the offline run
# A 100 GB gp3 data volume (500 MB/s) is attached as /dev/sdf and deleted with the instance.
# SUBNET=subnet-... picks the availability zone (default: the region's first default subnet).
# ROOT_GB=N sizes the system disk (default 30).
set -euo pipefail
here=$(dirname "$0"); . "$here/env.sh"
name=$1 ami=$2 type=$3 hours=$4; shift 4
market=() groups=("$("$here/sg.sh" airgap)")
for o in "$@"; do case $o in
  spot) market=(--instance-market-options 'MarketType=spot,SpotOptions={SpotInstanceType=one-time,InstanceInterruptionBehavior=terminate}') ;;
  online) groups+=("$("$here/sg.sh" setup)") ;;
esac; done
aws ec2 describe-key-pairs --key-names "$KEY_NAME" > /dev/null 2>&1 ||
  aws ec2 import-key-pair --key-name "$KEY_NAME" --public-key-material "$(ssh-keygen -y -f "$KEY_FILE" | base64 -w0)" \
    --tag-specifications "ResourceType=key-pair,Tags=[$TAGS]" > /dev/null
subnet=${SUBNET:-$(aws ec2 describe-subnets --filters Name=default-for-az,Values=true --query 'sort_by(Subnets,&AvailabilityZone)[0].SubnetId' --output text)}
root=$(aws ec2 describe-images --image-ids "$ami" --query 'Images[0].RootDeviceName' --output text)
userdata=$(printf '#!/bin/sh\nshutdown -h +%d\n' $((hours * 60)) | base64 -w0)
aws ec2 run-instances --image-id "$ami" --instance-type "$type" --key-name "$KEY_NAME" \
  --subnet-id "$subnet" --security-group-ids "${groups[@]}" --associate-public-ip-address \
  --instance-initiated-shutdown-behavior terminate --user-data "$userdata" "${market[@]}" \
  --metadata-options 'HttpTokens=required,HttpEndpoint=enabled' \
  --block-device-mappings "DeviceName=$root,Ebs={VolumeSize=${ROOT_GB:-30},VolumeType=gp3,DeleteOnTermination=true}" \
                          "DeviceName=/dev/sdf,Ebs={VolumeSize=100,VolumeType=gp3,Iops=6000,Throughput=500,DeleteOnTermination=true}" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$name},$TAGS]" "ResourceType=volume,Tags=[{Key=Name,Value=$name},$TAGS]" \
  --query 'Instances[0].InstanceId' --output text
