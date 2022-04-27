#!/bin/bash

## Test for Network segregation.

case $ACME_CA in
  pebble)
    test_net='acme_net'

  ;;
  boulder)
    test_net='boulder_bluenet'
  ;;
  *)
    echo "$0 $ACME_CA: invalid option."
    exit 1
esac

if [[ -z $GITHUB_ACTIONS ]]; then
  le_container_name="$(basename "${0%/*}")_$(date "+%Y-%m-%d_%H.%M.%S")"
else
  le_container_name="$(basename "${0%/*}")"
fi

run_le_container ${1:?} "$le_container_name" "--env SCOPE_NAMESPACE=primary"

# Create the $domains array from comma separated domains in TEST_DOMAINS.
IFS=',' read -r -a domains <<< "$TEST_DOMAINS"

# Cleanup function with EXIT trap
function cleanup {
  # Remove any remaining Nginx container(s) silently.
  for domain in "${domains[@]}"; do
    docker rm --force "$domain" > /dev/null 2>&1
  done
  # Cleanup the files created by this run of the test to avoid foiling following test(s).
  docker exec "$le_container_name" /app/cleanup_test_artifacts
  # Remove the LE container, as it it scoped and may affect following test(s).
  docker rm --force "$le_container_name" > /dev/null
}
trap cleanup EXIT

labels_map=(
  "nginx-proxy.letsencrypt.namespace=primary" 
  "nginx-proxy.letsencrypt.namespace=secondary" 
  "no-namespace=1"
)

# Run a separate nginx container for each domain in the $domains array.
# Start all the containers in a row so that docker-gen debounce timers fire only once.
i=0
for domain in "${domains[@]}"; do
  docker run --rm -d \
    --name "$domain" \
    -e "VIRTUAL_HOST=${domain}" \
    -e "LETSENCRYPT_HOST=${domain}" \
    --label "${labels_map[i]}" \
    nginx:alpine > /dev/null && echo "Started test web server for $domain with label ${labels_map[i]}"


  i=$(( $i + 1 ))
done

docker ps -a
docker logs "$le_container_name"

i=0
for domain in "${domains[@]}"; do
  if [ "${i}" != 0 ]; then
     echo "$domain does not belong to the same scope, cert should not be generated";

     service_data="$(docker exec "$le_container_name" cat /app/letsencrypt_service_data)"
     if grep -q "$domain" <<< "$service_data"; then
       echo "Domain $domain is on data list, but MUST not!"
     else
       echo "Domain $domain was not included in the service_data."
     fi
  else
      echo "$domain belongs to the same scope, cert should be generated";

      # Wait for a symlink at /etc/nginx/certs/$domain.crt
      wait_for_symlink "$domain" "$le_container_name"
  fi
  # Stop the Nginx container silently.
  docker stop "$domain" > /dev/null
  i=$(( $i + 1 ))
done

