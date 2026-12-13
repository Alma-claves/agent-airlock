# Manifest (the record of the values this tool added) calculations used by install.sh.
#
# An entry is one of the following.
#   {"path": [...], "value": V}    A key path that this tool created, and its value V
#   {"path": [...], "element": E}  An element E that this tool added to the array path
# The manifest is {"v": 1, "profiles": [...], "values": [entry...], "containers": [[...], ...]}. install.sh adds
# "version", the installed version, to it. It is not used in the calculations, and older manifests do not have it.
# containers are the paths of the objects and arrays that this tool newly created.

# List the entries in the settings. An array element is treated as one entry, even when it is an object.
def entries($node; $path):
  if ($node | type) == "object" then
    $node | to_entries[] as $kv | entries($kv.value; $path + [$kv.key])
  elif ($node | type) == "array" then
    $node[] as $element | {path: $path, element: $element}
  else
    {path: $path, value: $node}
  end;

def entries_of($node): [entries($node; [])];

def is_element($entry): $entry | has("element");

def same_entry($a; $b):
  $a.path == $b.path
  and (if is_element($a)
       then is_element($b) and $a.element == $b.element
       else (is_element($b) | not) and $a.value == $b.value
       end);

def contains_entry($list; $entry): any($list[]; same_entry(.; $entry));

# Return true if the path is in the settings. It is true when the key exists, even if the value is null.
def path_exists($settings; $path):
  if ($path | length) == 0 then true
  else ($settings | getpath($path[:-1])) as $parent
    | ($parent | type) == "object" and ($parent | has($path[-1]))
  end;

def has_entry($settings; $entry):
  if is_element($entry) then
    ($settings | getpath($entry.path)) as $array
    | ($array | type) == "array" and any($array[]; . == $entry.element)
  else
    path_exists($settings; $entry.path) and ($settings | getpath($entry.path)) == $entry.value
  end;

def path_text($path): $path | map(tostring) | join(".");

def entry_text($entry):
  if is_element($entry) then "\(path_text($entry.path)): \($entry.element | tojson)"
  else "\(path_text($entry.path)) = \($entry.value | tojson)"
  end;

# Remove only the first element with an equal value from the array. Even if the user put the same element more than
# once, only one is removed.
def remove_first($array; $element):
  ($array | index([$element])) as $at
  | if $at == null then $array else $array[:$at] + $array[$at + 1:] end;

# Remove the manifest entries from the settings. The result is {settings, removed, changed}.
#   removed: the entries that were removed
#   changed: the entries that were kept, not removed, because the user changed their values
def remove_entries($settings; $owned):
  reduce $owned[] as $entry ({settings: $settings, removed: [], changed: []};
    if is_element($entry) then
      if has_entry(.settings; $entry) then
        .settings |= setpath($entry.path; remove_first(getpath($entry.path); $entry.element))
        | .removed += [$entry]
      else . end
    elif has_entry(.settings; $entry) then
      .settings |= delpaths([$entry.path]) | .removed += [$entry]
    elif path_exists(.settings; $entry.path) then
      .changed += [$entry]
    else . end);

def is_empty_container: (type == "object" or type == "array") and length == 0;

# Remove the objects and arrays that this tool created and that are now empty, the deepest first.
def remove_empty_containers($settings; $containers):
  reduce ($containers | sort_by(length) | reverse)[] as $path ($settings;
    if path_exists(.; $path) and (getpath($path) | is_empty_container) then delpaths([$path]) else . end);

# Check the shape of the manifest. Return true if it is correct.
def valid_path: type == "array" and length > 0 and all(.[]; type == "string");
def valid_manifest:
  type == "object" and .v == 1
  and (.values | type) == "array"
  and all(.values[];
        type == "object" and (.path | valid_path)
        and ((has("value") and (has("element") | not)) or (has("element") and (has("value") | not))))
  and (.containers | type) == "array"
  and all(.containers[]; valid_path);

# Remove the entries that are no longer needed. The result is {settings, removed, changed, kept}.
#   kept: the entries that are kept in the manifest because they are still needed
def prune($current; $desired; $owned; $containers):
  entries_of($desired) as $wanted
  | ($owned | map(select(contains_entry($wanted; .) | not))) as $stale
  | ($owned | map(select(contains_entry($wanted; .)))) as $kept
  | remove_entries($current; $stale) as $result
  | {settings: remove_empty_containers($result.settings; $containers),
     removed: $result.removed, changed: $result.changed, kept: $kept};

# Build the manifest after the merge.
#   $before: the settings before the merge (after the entries that are no longer needed are removed)
#   $merged: the settings after the merge
#   $kept: the entries carried over from the previous manifest
def next_manifest($before; $merged; $desired; $kept; $containers; $profiles):
  entries_of($desired) as $wanted
  | ($wanted | map(select(contains_entry($kept; .) or (has_entry($before; .) | not)))) as $values
  | [$wanted[]
      | .path as $path
      | (if is_element(.) then ($path | length) else ($path | length) - 1 end) as $depth
      | range(1; $depth + 1) as $length
      | $path[:$length] as $prefix
      | ($merged | getpath($prefix) | type) as $kind
      | select((path_exists($before; $prefix) | not) and ($kind == "object" or $kind == "array"))
      | $prefix
    ] as $created
  | ($containers | map(select(path_exists($merged; .)))) as $still
  | {v: 1, profiles: $profiles, values: $values, containers: ($still + $created | unique)};

# Adopt an older install that has no manifest. The values in the current settings that match a value this tool can add
# (the base settings, all profiles, and the values of older versions) become the manifest entries. $sources is the
# array of those settings files.
def adopt($current; $sources):
  [$sources[] | entries_of(.)[]] as $candidates
  | {v: 1, profiles: [], values: ($candidates | map(select(has_entry($current; .))) | unique), containers: []};
