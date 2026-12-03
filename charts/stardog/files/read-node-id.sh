# Stardog's node ID may be a plain UUID or a binary member.id record.
read_stardog_node_id() {
  local path="$1" hex candidate
  local uuid_pattern='^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
  hex="$(od -An -v -tx1 "$path" | tr -d ' \n')" || return 1
  case "$hex" in
    000000096d656d6265722e69640000008000000024*)
      # Four-byte key length, member.id, type 0x80, four-byte UUID length.
      [ "${#hex}" -eq 114 ] || return 1
      candidate="$(tail -c 36 "$path" | LC_ALL=C grep -aE "$uuid_pattern")" || return 1
      ;;
    *)
      # Accept only text-sized inputs; never put a binary record into a shell variable.
      if [ "${#hex}" -eq 72 ] ||
         { [ "${#hex}" -eq 74 ] && [[ "$hex" == *0a ]]; } ||
         { [ "${#hex}" -eq 76 ] && [[ "$hex" == *0d0a ]]; }; then
        # Strip line endings before decoding text so CRLF files work too.
        candidate="$(tr -d '\r\n' < "$path" | LC_ALL=C grep -aE "$uuid_pattern")" || return 1
      else
        return 1
      fi
      ;;
  esac
  [[ "$candidate" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] || return 1
  printf '%s\n' "$candidate"
}
