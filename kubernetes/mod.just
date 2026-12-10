set default-list
set default-script
set quiet
set script-interpreter := ['bash', '-euo', 'pipefail']
set shell := ['bash', '-euo', 'pipefail', '-c']

[doc('Prune pods in Failed, Pending, or Succeeded state')]
prune-pods:
    for phase in Failed Pending Succeeded; do
        kubectl delete pods -A --field-selector status.phase="$phase" --ignore-not-found=true
    done

[arg('resource', pattern='hr|ks|gitrepo|ocirepo|es')]
[doc('Sync a resource')]
sync resource:
    kubectl get {{ resource }} --no-headers -A | while read -r ns name _; do
        kubectl -n "$ns" annotate --field-manager flux-client-side-apply --overwrite {{ resource }} "$name" \
            "force-sync=$(date +%s)" \
            "reconcile.fluxcd.io/requestedAt=$(date +%s)" \
            "reconcile.fluxcd.io/forceAt=$(date +%s)"
    done


[doc('Browse a PVC')]
browse-pvc ns='' claim='' user='65532':
    set -euo pipefail
    command -v gum >/dev/null || just log fatal "Missing gum"
    command -v kubectl >/dev/null || just log fatal "Missing kubectl"

    claim="{{ claim }}"
    ns="{{ ns }}"
    user="{{ user }}"

    if [[ -z "$claim" ]]; then
        claim=$(gum input --placeholder 'PVC name')
    fi
    [[ -n "$claim" ]] || just log fatal "No PVC specified"

    if [[ -z "$ns" ]]; then
        ns=$(gum input --placeholder 'Namespace')
    fi
    [[ -n "$ns" ]] || just log fatal "No namespace specified"

    if [[ -z "$user" ]]; then
        user=$(gum input --placeholder 'User ID' --value '65532')
    fi
    [[ -n "$user" ]] || just log fatal "No user ID specified"

    [[ "$user" =~ ^[0-9]+$ ]] || just log fatal "User ID must be numeric"

    pod="filebrowser-${claim}"

    just log info \
        "Starting File Browser" \
        "claim" "$claim" \
        "namespace" "$ns" \
        "user" "$user"

    kubectl run "$pod" \
        --image=filebrowser/filebrowser:latest \
        --restart=Never \
        --namespace="$ns" \
        --overrides="{
            \"spec\": {
                \"securityContext\": {
                    \"runAsUser\": $user,
                    \"runAsGroup\": $user
                },
                \"containers\": [{
                    \"name\": \"filebrowser\",
                    \"image\": \"filebrowser/filebrowser:latest\",
                    \"args\": [
                        \"--address\", \"0.0.0.0\",
                        \"--port\", \"80\",
                        \"--noauth\",
                        \"--root\", \"/data\",
                        \"--config\", \"/tmp/settings.json\",
                        \"--database\", \"/tmp/filebrowser.db\"
                    ],
                    \"ports\": [{
                        \"containerPort\": 80
                    }],
                    \"volumeMounts\": [{
                        \"mountPath\": \"/data\",
                        \"name\": \"data\"
                    }, {
                        \"mountPath\": \"/config\",
                        \"name\": \"config\"
                    }]
                }],
                \"volumes\": [{
                    \"name\": \"data\",
                    \"persistentVolumeClaim\": {
                        \"claimName\": \"$claim\"
                    }
                }, {
                    \"name\": \"config\",
                    \"emptyDir\": {}
                }]
            }
        }"

    trap 'kubectl delete pod "$pod" --namespace="$ns" --ignore-not-found >/dev/null 2>&1 || true' EXIT

    kubectl wait "pod/$pod" \
        --for=condition=Ready \
        --namespace="$ns" \
        --timeout=60s

    just log info "Opening File Browser at http://localhost:8080"

    xdg-open http://localhost:8080 >/dev/null 2>&1 &

    kubectl port-forward \
        "pod/$pod" \
        8080:80 \
        --namespace="$ns"

[doc('Open a VNC session to a VM')]
vnc vm='' ns='':
    command -v gum >/dev/null || just log fatal "Missing gum"
    command -v kubectl >/dev/null || just log fatal "Missing kubectl"
    command -v virtctl >/dev/null || just log fatal "Missing virtctl"
    command -v vncviewer >/dev/null || just log fatal "Missing vncviewer"

    if [[ -z "{{ vm }}" ]]; then
        if [[ -z "{{ ns }}" ]]; then
            selection=$(kubectl get virtualmachines -A \
                -o jsonpath='{range .items[*]}{.metadata.namespace}{"\t"}{.metadata.name}{"\n"}{end}' |
                gum choose --header 'Select VM')

            [[ -n "$selection" ]] || just log fatal "No VM selected"

            selected_ns="${selection%%$'\t'*}"
            selected_vm="${selection#*$'\t'}"

            virtctl vnc \
                --vnc-type=tiger \
                --vnc-path=/usr/bin/vncviewer \
                --namespace "$selected_ns" \
                "$selected_vm"
        else
            selection=$(kubectl get virtualmachines \
                -n "{{ ns }}" \
                -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' |
                gum choose --header 'Select VM')

            [[ -n "$selection" ]] || just log fatal "No VM selected"

            virtctl vnc \
                --vnc-type=tiger \
                --vnc-path=/usr/bin/vncviewer \
                --namespace "{{ ns }}" \
                "$selection"
        fi
    else
        virtctl vnc \
            --vnc-type=tiger \
            --vnc-path=/usr/bin/vncviewer \
            --namespace "{{ ns }}" \
            "{{ vm }}"
    fi


[doc('Connect to a VM console')]
console vm='' ns='':
    command -v gum >/dev/null || just log fatal "Missing gum"
    command -v kubectl >/dev/null || just log fatal "Missing kubectl"
    command -v virtctl >/dev/null || just log fatal "Missing virtctl"

    if [[ -z "{{ vm }}" ]]; then
        if [[ -z "{{ ns }}" ]]; then
            selection=$(kubectl get virtualmachines -A \
                -o jsonpath='{range .items[*]}{.metadata.namespace}{"\t"}{.metadata.name}{"\n"}{end}' |
                gum choose --header 'Select VM')

            [[ -n "$selection" ]] || just log fatal "No VM selected"

            selected_ns="${selection%%$'\t'*}"
            selected_vm="${selection#*$'\t'}"

            virtctl console \
                --namespace "$selected_ns" \
                "$selected_vm"
        else
            selection=$(kubectl get virtualmachines \
                -n "{{ ns }}" \
                -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' |
                gum choose --header 'Select VM')

            [[ -n "$selection" ]] || just log fatal "No VM selected"

            virtctl console \
                --namespace "{{ ns }}" \
                "$selection"
        fi
    else
        virtctl console \
            --namespace "{{ ns }}" \
            "{{ vm }}"
    fi


[doc('Unlock stale locks in a VolSync Restic repository')]
unlock-restic ns='' name='':
    command -v gum >/dev/null || just log fatal "Missing gum"
    command -v kubectl >/dev/null || just log fatal "Missing kubectl"
    command -v jq >/dev/null || just log fatal "Missing jq"
    command -v restic >/dev/null || just log fatal "Missing restic"

    ns="{{ ns }}"
    name="{{ name }}"

    if [[ -z "$name" ]]; then
        if [[ -z "$ns" ]]; then
            selection=$(kubectl get replicationsources -A \
                -o json |
                jq -r '.items[] | "\(.metadata.namespace)\t\(.metadata.name)"' |
                sort |
                gum choose --header 'Select VolSync ReplicationSource')

            [[ -n "$selection" ]] || just log fatal "No ReplicationSource selected"

            ns="${selection%%$'\t'*}"
            name="${selection#*$'\t'}"
        else
            name=$(kubectl get replicationsources \
                -n "$ns" \
                -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' |
                gum choose --header "Select ReplicationSource in $ns")

            [[ -n "$name" ]] || just log fatal "No ReplicationSource selected"
        fi
    fi

    [[ -n "$ns" ]] || just log fatal "No namespace specified"

    source=$(kubectl get replicationsource "$name" -n "$ns" -o json)
    secret=$(jq -r '.spec.restic.repository // empty' <<< "$source")

    [[ -n "$secret" ]] || just log fatal "No Restic repository Secret configured"

    was_paused=$(jq -r '.spec.paused // false' <<< "$source")

    just log info "Preparing Restic repository unlock: namespace=$ns replication=$name secret=$secret"

    gum confirm "Pause $ns/$name and unlock its Restic repository?" ||
        just log fatal "Cancelled"

    cleanup() {
        local status=$?
        trap - EXIT

        unset RESTIC_REPOSITORY RESTIC_PASSWORD
        unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY

        if [[ "$was_paused" != "true" ]]; then
            kubectl patch replicationsource "$name" \
                -n "$ns" \
                --type=merge \
                -p '{"spec":{"paused":false}}' >/dev/null ||
                just log fatal "Failed to resume ReplicationSource $ns/$name"
        fi

        exit "$status"
    }

    trap cleanup EXIT

    kubectl patch replicationsource "$name" \
        -n "$ns" \
        --type=merge \
        -p '{"spec":{"paused":true}}' >/dev/null

    just log info "Waiting for active VolSync jobs to finish"

    for attempt in {1..30}; do
        active=$(kubectl get jobs -n "$ns" -o json |
            jq '[.items[] | select(
                (.metadata.name | startswith("volsync-src-") or startswith("volsync-dst-"))
                and ((.status.active // 0) > 0)
            )] | length')

        [[ "$active" == "0" ]] && break

        if [[ "$attempt" == "30" ]]; then
            just log fatal "VolSync jobs are still active; refusing to unlock"
        fi

        sleep 2
    done

    get_secret_value() {
        kubectl get secret "$secret" \
            -n "$ns" \
            -o "jsonpath={.data.$1}" |
            base64 -d
    }

    export RESTIC_REPOSITORY="$(get_secret_value RESTIC_REPOSITORY)"
    export RESTIC_PASSWORD="$(get_secret_value RESTIC_PASSWORD)"
    export AWS_ACCESS_KEY_ID="$(get_secret_value AWS_ACCESS_KEY_ID)"
    export AWS_SECRET_ACCESS_KEY="$(get_secret_value AWS_SECRET_ACCESS_KEY)"

    [[ -n "$RESTIC_REPOSITORY" ]] || just log fatal "RESTIC_REPOSITORY is empty"
    [[ -n "$RESTIC_PASSWORD" ]] || just log fatal "RESTIC_PASSWORD is empty"

    restic_version=$(restic version)
    just log info "Using $restic_version"

    if [[ "$restic_version" != *"0.19.1"* ]]; then
        just log fatal "Expected Restic 0.19.1 to match the VolSync version"
    fi

    just log info "Unlocking Restic repository"

    restic unlock

    just log info "Restic repository unlocked successfully"
