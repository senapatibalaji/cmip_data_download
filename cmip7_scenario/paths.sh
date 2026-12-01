# The output file of one dataset (one line of a task list). Used by common.sh (download + regrid),
# submit.sh (skips finished datasets) and status.sh, so they always agree. Needs config.sh loaded.
#   final_path VAR LEVEL DATASET_ID MODEL MEMBER GRID BRANDING FREQ
final_path() {
    local var=$1 level=$2 ds=$3 model=$4 member=$5 grid=$6 branding=$7 freq=$8 kind exp
    local -a d
    [[ "$level" == "-" ]] && level=""
    IFS=. read -r -a d <<< "$ds"   # MIP-DRS7.CMIP7.<activity>.<institution>.<model>.<experiment>...
    exp=${d[5]}
    kind="regridded_${GRID_NAME}"
    [[ " $NO_REGRID " == *" $var "* ]] && kind="native"
    echo "${OUT_DIR}/${kind}/${exp}/${var}_${freq}_${branding}${level:+_lev${level}}/${var}_${exp}_${model}_${member}_${grid}.nc"
}
