. $HOME/svsm_test/keylime-venv/bin/activate
export KEYLIME_DIR=$HOME/svsm_test/keylime-state
for c in verifier registrar tenant ca logging; do
  export KEYLIME_${c^^}_CONFIG=$HOME/svsm_test/keylime-conf/$c.conf
done
export KEYLIME_VERIFIER_MODE=push
export KEYLIME_TENANT_REQUIRE_EK_CERT=False
