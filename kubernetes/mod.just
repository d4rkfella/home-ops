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

[arg('namespace', pattern='[a-z0-9-]+')]
[arg('name', pattern='[a-z0-9-]+')]
[doc('Unlock a VolSync Restic repository')]
unlock-restic namespace='' name='' image='quay.io/backube/volsync:0.17.0':
    set -euo pipefail

    command -v kubectl >/dev/null || just log fatal "Missing kubectl"

    namespace="{{ namespace }}"
    name="{{ name }}"
    image="{{ image }}"

    if [[ -z "$namespace" || -z "$name" ]]; then
        command -v gum >/dev/null || just log fatal "Missing gum"

        if [[ -n "$namespace" ]]; then
            selection=$(kubectl get replicationsource -n "$namespace" \
                -o jsonpath='{range .items[*]}{.metadata.namespace}{"\t"}{.metadata.name}{"\t"}{.spec.restic.repository}{"\n"}{end}' |
                gum choose --header 'Select ReplicationSource')
        else
            selection=$(kubectl get replicationsource -A \
                -o jsonpath='{range .items[*]}{.metadata.namespace}{"\t"}{.metadata.name}{"\t"}{.spec.restic.repository}{"\n"}{end}' |
                gum choose --header 'Select ReplicationSource')
        fi

        [[ -n "$selection" ]] || just log fatal "No ReplicationSource selected"

        IFS=$'\t' read -r namespace name secret <<< "$selection"
    else
        secret=$(kubectl get replicationsource "$name" -n "$namespace" \
            -o jsonpath='{.spec.restic.repository}')
    fi

    [[ -n "$secret" ]] || just log fatal "No Restic repository Secret found"

    kubectl get secret "$secret" -n "$namespace" >/dev/null ||
        just log fatal "Secret $secret not found in $namespace"

    # Refuse to unlock while the selected VolSync backup is running.
    source_job="volsync-src-${name}"
    active=$(kubectl get job "$source_job" -n "$namespace" \
        -o jsonpath='{.status.active}' 2>/dev/null || true)

    if [[ "$active" =~ ^[1-9] ]]; then
        just log fatal "VolSync backup is still running: $source_job"
    fi

    original_paused=$(kubectl get replicationsource "$name" -n "$namespace" \
        -o jsonpath='{.spec.paused}')

    [[ "$original_paused" == "true" ]] || original_paused="false"

    unlock_job="restic-unlock-${name}-$(date +%s)"
    paused_by_recipe=false

    cleanup() {
        kubectl delete job "$unlock_job" -n "$namespace" \
            --ignore-not-found --wait=false >/dev/null 2>&1 || true

        if [[ "$paused_by_recipe" == "true" && "$original_paused" == "false" ]]; then
            kubectl patch replicationsource "$name" -n "$namespace" \
                --type=merge -p '{"spec":{"paused":false}}' >/dev/null || true
        fi
    }

    trap cleanup EXIT

    just log info \
        "Unlocking Restic repository" \
        "application" "$name" \
        "namespace" "$namespace" \
        "secret" "$secret"

    if [[ "$original_paused" == "false" ]]; then
        kubectl patch replicationsource "$name" -n "$namespace" \
            --type=merge -p '{"spec":{"paused":true}}' >/dev/null

        paused_by_recipe=true
    fi

    kubectl apply -f - <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: ${unlock_job}
  namespace: ${namespace}
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: unlock
          image: ${image}
          command:
            - /bin/sh
            - -c
            - restic unlock
          envFrom:
            - secretRef:
                name: ${secret}
EOF

    if kubectl wait --for=condition=complete \
        "job/${unlock_job}" -n "$namespace" --timeout=120s; then

        kubectl logs "job/${unlock_job}" -n "$namespace"

        just log info "Restic repository unlocked successfully"
    else
        kubectl logs "job/${unlock_job}" -n "$namespace" || true
        just log fatal "Restic unlock failed"
    fi
