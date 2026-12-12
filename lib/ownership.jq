# install.sh が使う、台帳（このツールが加えた値の記録）の計算。
#
# 項目（entry）は次のどちらかである。
#   {"path": [...], "value": V}    このツールが作ったキー path と、その値 V
#   {"path": [...], "element": E}  このツールが配列 path に足した要素 E
# 台帳は {"v": 1, "profiles": [...], "values": [項目...], "containers": [[...], ...]} である。install.sh は、これに
# 導入した版の "version" を加える。計算には使わず、以前の台帳にはない。
# containers は、このツールが新しく作ったオブジェクトと配列のパスである。

# 設定の中の項目を列挙する。配列の要素はオブジェクトでも 1 つの項目として扱う。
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

# パスが設定の中にあれば真を返す。値が null でもキーがあれば真である。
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

# 配列から、値の等しい最初の要素だけを除く。利用者が同じ要素を重ねて置いていても、1 つだけ除く。
def remove_first($array; $element):
  ($array | index([$element])) as $at
  | if $at == null then $array else $array[:$at] + $array[$at + 1:] end;

# 台帳の項目を設定から除く。結果は {settings, removed, changed} である。
#   removed: 除いた項目
#   changed: 利用者が値を書き換えていたため、除かずに残した項目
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

# このツールが作ったオブジェクトと配列のうち、中身がなくなったものを、深いものから除く。
def remove_empty_containers($settings; $containers):
  reduce ($containers | sort_by(length) | reverse)[] as $path ($settings;
    if path_exists(.; $path) and (getpath($path) | is_empty_container) then delpaths([$path]) else . end);

# 台帳の形を確かめる。正しければ真を返す。
def valid_path: type == "array" and length > 0 and all(.[]; type == "string");
def valid_manifest:
  type == "object" and .v == 1
  and (.values | type) == "array"
  and all(.values[];
        type == "object" and (.path | valid_path)
        and ((has("value") and (has("element") | not)) or (has("element") and (has("value") | not))))
  and (.containers | type) == "array"
  and all(.containers[]; valid_path);

# 不要になった項目を除く。結果は {settings, removed, changed, kept} である。
#   kept: 今回も必要なため、台帳に残す項目
def prune($current; $desired; $owned; $containers):
  entries_of($desired) as $wanted
  | ($owned | map(select(contains_entry($wanted; .) | not))) as $stale
  | ($owned | map(select(contains_entry($wanted; .)))) as $kept
  | remove_entries($current; $stale) as $result
  | {settings: remove_empty_containers($result.settings; $containers),
     removed: $result.removed, changed: $result.changed, kept: $kept};

# 重ね合わせの後の台帳を作る。
#   $before: 重ね合わせの前の設定（不要な項目を除いた後）
#   $merged: 重ね合わせの後の設定
#   $kept: 前の台帳から引き継ぐ項目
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

# 台帳のない以前の導入を取り込む。今の設定にある値のうち、このツールが加えうる値（標準、すべてのプロファイル、
# 以前の版の値）に一致するものを、台帳の項目とする。$sources は、それらの設定ファイルの配列である。
def adopt($current; $sources):
  [$sources[] | entries_of(.)[]] as $candidates
  | {v: 1, profiles: [], values: ($candidates | map(select(has_entry($current; .))) | unique), containers: []};
