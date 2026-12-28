# Tie disk encryption to this computer's TPM: enable, disable or status
[group("system")]
disk-lock ACTION="status":
    sudo /usr/libexec/bazzite-image/disk-lock {{ quote(ACTION) }}

# Set up the swap file for hibernation: enable, disable or status
[group("system")]
hibernation ACTION="status":
    sudo /usr/libexec/bazzite-image/hibernation {{ quote(ACTION) }}

# Create an SSH key stored in the TPM: enable or disable
[group("system")]
ssh-tpm-key ACTION="enable":
    /usr/libexec/bazzite-image/ssh-tpm-key {{ quote(ACTION) }}
