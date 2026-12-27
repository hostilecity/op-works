# Sorts out what a dump holds (ansible/restore.yml), in PostgreSQL's container, from the dump on its input. pg_restore's own list of it is
# split into the folder $1, each part in the list's own order, for one who may make what is in it:
#   schemas     the app's user. First, as an extension may be in one.
#   trusted     the app's user: the extensions that PostgreSQL lets a database's owner make, with their comments. They are then the app's,
#               as an app that made its own has them, so it can change, update and drop them.
#   extensions  the superuser: every other extension, with its comment.
#   rest        the app's user.
# A name that isn't recognised goes to the superuser, who may make any. Run with bash -euo pipefail.
umask 077
rm -rf "$1"
mkdir "$1"
cd "$1"
psql --no-psqlrc --no-align --tuples-only --dbname=postgres --command 'SELECT DISTINCT name FROM pg_available_extension_versions WHERE trusted' \
  > names < /dev/null
pg_restore --list > all
touch schemas trusted extensions rest
awk '
  FILENAME == "names" { trusted[$0] = 1; next }
  !/^[0-9]/ { next }
  $4 == "SCHEMA" { print > "schemas"; next }
  $4 == "EXTENSION" || ($4 == "COMMENT" && $5 == "-" && $6 == "EXTENSION") {
    name = $6
    if ($4 == "COMMENT") { name = $7; gsub(/^"|"$/, "", name) }
    print > (name in trusted ? "trusted" : "extensions")
    next
  }
  { print > "rest" }
' names all
