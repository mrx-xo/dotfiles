#!/bin/bash
# Diff Haven publishes a count. Reloads and wake events need no Emacs round trip.
count_file="$HOME/.emacs.d/var/review-alerts/count"
count=0
if [[ -r "$count_file" ]]; then
  read -r count < "$count_file"
fi

if [[ "$count" =~ ^[1-9][0-9]*$ ]]; then
  noun=reviews
  [[ "$count" == 1 ]] && noun=review
  sketchybar --set review_ready drawing=on label="$count $noun"
else
  sketchybar --set review_ready drawing=off
fi
