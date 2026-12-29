# Try to write to a private folder of yours as user $2. Prints who owns the
# folder as seen from inside; succeeds if the new file is yours outside too.
try_user() {  # FOLDER UID:GID
  rm -f "$1/file"
  docker run --rm --pull=never --network none --user "$2" \
#@if docker
    --cap-drop=ALL --security-opt=no-new-privileges ${selinux[@]+"${selinux[@]}"} \
#@end
#@if colima
    --cap-drop=ALL --security-opt=no-new-privileges \
#@end
    -v "$1:/probe" --entrypoint /bin/sh "$GW_IMAGE" \
    -c 'stat -c %u:%g /probe; touch /probe/file 2>/dev/null || true' || return 1
  [ -f "$1/file" ] && [ -O "$1/file" ]
}

