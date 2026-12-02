#!/bin/bash
# RHEL Hardening Audit Report Tool - HTML Format
# Compatible with RHEL 6, 7, 8, and 9
# Read-only compliance checker - NO CHANGES APPLIED
# Rev09 changes:
#   - 1.c: telnet-server = FAIL, telnet client only = WARN (not FAIL), none = PASS
#   - 6.b/c/d: check audit rules by content (auditctl -l) not by filename
set -o pipefail

TIMESTAMP=$(date +%Y%m%d-%H%M%S)
IPADDRESS=$(hostname -I 2>/dev/null | awk '{print $1}' | tr -d '\n' || hostname -i 2>/dev/null | tr -d '\n')
REPORT_FILE="/tmp/rhel_hardening_audit_${IPADDRESS}_${TIMESTAMP}.html"
SCRIPT_NAME=$(basename "$0")
PASS=0
FAIL=0
WARN=0
ERROR=0
TOTAL_SECTIONS=11
CURRENT_SECTION=0

show_progress() {
    CURRENT_SECTION=$((CURRENT_SECTION + 1))
    PERCENT=$((CURRENT_SECTION * 100 / TOTAL_SECTIONS))
    printf "\r[%3d%%] Section %d/%d: %s" "$PERCENT" "$CURRENT_SECTION" "$TOTAL_SECTIONS" "$1" >&2
}

# Detect RHEL version
if [ -f /etc/redhat-release ]; then
    RHEL_VERSION=$(grep -oE '[0-9]+' /etc/redhat-release | head -1)
else
    RHEL_VERSION=0
fi

check_pass() {
    echo "<tr class='pass'><td>✓</td><td>$1</td><td>$2</td></tr>" >> "$REPORT_FILE"
    ((PASS++))
}

check_fail() {
    echo "<tr class='fail'><td>✗</td><td>$1</td><td>$2</td></tr>" >> "$REPORT_FILE"
    ((FAIL++))
}

check_warn() {
    echo "<tr class='warn'><td>⚠</td><td>$1</td><td>$2</td></tr>" >> "$REPORT_FILE"
    ((WARN++))
}

check_error() {
    echo "<tr class='error'><td>⊘</td><td>$1</td><td>ERROR: $2</td></tr>" >> "$REPORT_FILE"
    ((ERROR++))
}

check_info() {
    echo "<tr class='info'><td>ℹ</td><td>$1</td><td>$2</td></tr>" >> "$REPORT_FILE"
}

# Version-aware service check
check_service_active() {
    local svc=$1
    # Try service command first (works on all RHEL versions)
    if service $svc status &>/dev/null 2>&1; then
        return 0
    fi
    # Fallback to systemctl for RHEL 7+
    if command -v systemctl &>/dev/null; then
        systemctl is-active $svc &>/dev/null 2>&1
        return $?
    fi
    # Last resort: check if process is running
    pgrep -x $svc &>/dev/null 2>&1
}

check_service_enabled() {
    local svc=$1
    # Try chkconfig first (RHEL 6)
    if command -v chkconfig &>/dev/null; then
        if chkconfig --list $svc 2>/dev/null | grep -q "3:on"; then
            return 0
        fi
    fi
    # Try systemctl (RHEL 7+)
    if command -v systemctl &>/dev/null; then
        systemctl is-enabled $svc &>/dev/null 2>&1
        return $?
    fi
    return 1
}

SAFE_OUT=""
safe_run() {
    local label="$1"; shift
    local out rc
    out=$("$@" 2>&1)
    rc=$?
    if [ $rc -ne 0 ]; then
        check_error "$label" "${out:-command failed (exit $rc)}"
        SAFE_OUT=""
        return 1
    fi
    SAFE_OUT="$out"
    return 0
}

# HTML Header
cat > "$REPORT_FILE" << 'EOFHTML'
<!DOCTYPE html>
<html>
<head>
    <meta charset="UTF-8">
    <title>RHEL Hardening Audit Report</title>
    <style>
        body { font-family: Arial, sans-serif; margin: 20px; background: #f5f5f5; }
        .container { max-width: 1200px; margin: 0 auto; background: white; padding: 30px; box-shadow: 0 0 10px rgba(0,0,0,0.1); }
        h1 { color: #333; border-bottom: 3px solid #0066cc; padding-bottom: 10px; }
        h2 { color: #0066cc; margin-top: 30px; border-bottom: 1px solid #ddd; padding-bottom: 5px; }
        .header-info { background: #f9f9f9; padding: 15px; border-radius: 5px; margin-bottom: 20px; }
        .header-info p { margin: 5px 0; }
        table { width: 100%; border-collapse: collapse; margin: 20px 0; }
        th { background: #0066cc; color: white; padding: 12px; text-align: left; }
        td { padding: 10px; border-bottom: 1px solid #ddd; }
        .pass { background: #e8f5e9; }
        .fail { background: #ffebee; }
        .warn { background: #fff3e0; }
        .error { background: #f3e5f5; }
        .info { background: #e3f2fd; }
        .pass td:first-child { color: #4caf50; font-weight: bold; font-size: 18px; }
        .fail td:first-child { color: #f44336; font-weight: bold; font-size: 18px; }
        .warn td:first-child { color: #ff9800; font-weight: bold; font-size: 18px; }
        .error td:first-child { color: #9c27b0; font-weight: bold; font-size: 18px; }
        .summary { display: flex; justify-content: space-around; margin: 30px 0; }
        .summary-box { text-align: center; padding: 20px; border-radius: 5px; flex: 1; margin: 0 10px; }
        .summary-box h3 { margin: 0; font-size: 36px; }
        .summary-box p { margin: 5px 0; color: #666; }
        .pass-box { background: #e8f5e9; border: 2px solid #4caf50; }
        .fail-box { background: #ffebee; border: 2px solid #f44336; }
        .warn-box { background: #fff3e0; border: 2px solid #ff9800; }
        .score-box { background: #e3f2fd; border: 2px solid #2196f3; }
    </style>
</head>
<body>
<div class="container">
EOFHTML

# Add header info
cat >> "$REPORT_FILE" << EOF
<h1>RHEL Hardening Audit Report</h1>
<div class="header-info">
    <p><strong>Generated:</strong> $(date)</p>
    <p><strong>Hostname:</strong> $(hostname)</p>
    <p><strong>IP Address:</strong> $(hostname -I 2>/dev/null | awk '{print $1}' || hostname -i 2>/dev/null)</p>
    <p><strong>All IPs:</strong> $(hostname -I 2>/dev/null || hostname -i 2>/dev/null)</p>
    <p><strong>OS:</strong> $(cat /etc/redhat-release 2>/dev/null || echo "Unknown")</p>
    <p><strong>RHEL Version:</strong> $RHEL_VERSION</p>
    <p><strong>Kernel:</strong> $(uname -r)</p>
    <p><strong>Uptime:</strong> $(uptime | sed 's/.*up //' | sed 's/,.*//' | sed 's/  */ /g')</p>
    <p><strong>Script:</strong> $SCRIPT_NAME</p>
</div>
EOF

#=================================================================================
show_progress "Post Installation Procedures"
echo "<h2>1. Post Installation Procedures</h2><table><tr><th>Status</th><th>Check</th><th>Details</th></tr>" >> "$REPORT_FILE"

# 1.a Update System
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>1.a Update System</td></tr>" >> "$REPORT_FILE"
LAST_UPDATE=$(rpm -qa --last | head -1)
PACKAGE_NAME=$(echo "$LAST_UPDATE" | awk '{print $1}')
PACKAGE_DATE=$(echo "$LAST_UPDATE" | awk '{print $2, $3, $4, $5, $6}')
check_pass "Last Package Updated" "$PACKAGE_NAME on $PACKAGE_DATE"

if [ "$RHEL_VERSION" -ge 8 ]; then
    LAST_PKG_MGR=$(dnf history list 2>/dev/null | head -2 | tail -1)
    PKG_MGR="DNF"
else
    LAST_PKG_MGR=$(yum history list 2>/dev/null | head -3 | tail -1)
    PKG_MGR="YUM"
fi

if [ -n "$LAST_PKG_MGR" ]; then
    PKG_DATE=$(echo "$LAST_PKG_MGR" | awk '{print $4, $5, $6}')
    PKG_CMD=$(echo "$LAST_PKG_MGR" | awk '{print $3}')
    check_pass "Last $PKG_MGR Activity" "$PKG_CMD on $PKG_DATE"
else
    check_warn "Last $PKG_MGR Activity" "No history found"
fi

# 1.b Enable SELinux
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>1.b Enable SELinux</td></tr>" >> "$REPORT_FILE"
SELINUX_CONFIG=$(grep "^SELINUX=" /etc/selinux/config 2>/dev/null | cut -d= -f2)
SELINUXTYPE_CONFIG=$(grep "^SELINUXTYPE=" /etc/selinux/config 2>/dev/null | cut -d= -f2)

if [ "$SELINUX_CONFIG" = "enforcing" ]; then
    check_pass "SELinux Config" "SELINUX=enforcing"
else
    check_fail "SELinux Config" "SELINUX=${SELINUX_CONFIG:-Not set} (should be enforcing)"
fi

if [ "$SELINUXTYPE_CONFIG" = "targeted" ]; then
    check_pass "SELinux Type" "SELINUXTYPE=targeted"
else
    check_fail "SELinux Type" "SELINUXTYPE=${SELINUXTYPE_CONFIG:-Not set} (should be targeted)"
fi

# 1.c Remove unsafe packages
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>1.c Remove Unsafe Packages</td></tr>" >> "$REPORT_FILE"

# Telnet: server = FAIL, client only = PASS (WARN to remove), none = PASS
TELNET_SERVER=$(rpm -qa | grep -E "^telnet-server")
TELNET_CLIENT=$(rpm -qa | grep -E "^telnet-[0-9]")
if [ -n "$TELNET_SERVER" ]; then
    check_fail "Telnet Server" "Installed: $TELNET_SERVER (must be removed)"
elif [ -n "$TELNET_CLIENT" ]; then
    check_info "Telnet Client" "Installed: $TELNET_CLIENT (client only — recommend removal, use ssh instead)"
else
    check_pass "Telnet" "Not installed"
fi

# Other unsafe packages (excluding telnet — handled above)
UNSAFE_PKGS=$(rpm -qa | grep -E "^rsh|^talk|^xinetd|^ypbind|^ypserv|^tftp-server|^vsftpd|^finger|^rlogin|^rexec|^rwhod|^rwho")
if [ -z "$UNSAFE_PKGS" ]; then
    check_pass "Other Unsafe Packages" "None found"
else
    check_fail "Other Unsafe Packages" "Found: $(echo $UNSAFE_PKGS | tr '\n' ', ' | sed 's/, $//')"
fi

# 1.d Set Hostname
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>1.d Set Hostname</td></tr>" >> "$REPORT_FILE"
HOSTNAME=$(hostname)
check_pass "Hostname" "$HOSTNAME"

HOSTNAME_FILE=$(cat /etc/hostname 2>/dev/null | tr -d '\n')
if [ "$HOSTNAME" = "$HOSTNAME_FILE" ]; then
    check_pass "/etc/hostname" "Synchronized"
else
    check_fail "/etc/hostname" "Mismatch: file=$HOSTNAME_FILE, command=$HOSTNAME"
fi

if grep -q "$HOSTNAME" /etc/hosts; then
    check_pass "Hostname in /etc/hosts" "Configured"
else
    check_fail "Hostname in /etc/hosts" "Not found"
fi

# 1.e Time synchronization
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>1.e Time Synchronization</td></tr>" >> "$REPORT_FILE"
if [ "$RHEL_VERSION" -eq 6 ]; then
    if check_service_active ntpd; then
        check_pass "NTP Service" "Active"
        NTP_SERVERS=$(grep "^server" /etc/ntp.conf 2>/dev/null | awk '{print $2}' | tr '\n' ', ' | sed 's/, $//')
        if [ -n "$NTP_SERVERS" ]; then
            check_pass "NTP Servers" "$NTP_SERVERS"
        else
            check_warn "NTP Servers" "Not configured"
        fi
    else
        check_fail "NTP Service" "Not active"
    fi
else
    if check_service_active chronyd; then
        check_pass "Chronyd Service" "Active"
        safe_run "NTP Sources" chronyc sources
        if [ $? -eq 0 ] && [ -n "$SAFE_OUT" ]; then
            NTP_SOURCES=$(echo "$SAFE_OUT" | grep -E "^\^[*+-]" | wc -l)
            if [ "$NTP_SOURCES" -gt 0 ]; then
                NTP_LIST=$(echo "$SAFE_OUT" | grep -E "^\^[*+-]" | awk '{print $2}' | tr '\n' ', ' | sed 's/, $//')
                check_pass "NTP Sources" "$NTP_SOURCES source(s): $NTP_LIST"
            else
                check_warn "NTP Sources" "No active sources"
            fi
        fi
    else
        check_fail "Chronyd Service" "Not active"
    fi
fi

# 1.f Install audit and integrity tools
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>1.f Install Audit and Integrity Tools</td></tr>" >> "$REPORT_FILE"

if rpm -q aide &>/dev/null; then
    check_pass "AIDE Package" "Installed"
else
    check_fail "AIDE Package" "Not installed"
fi

if [ -f /var/lib/aide/aide.db.gz ]; then
    DB_DATE=$(stat -c '%y' /var/lib/aide/aide.db.gz | cut -d' ' -f1)
    DB_AGE_DAYS=$(( ($(date +%s) - $(stat -c '%Y' /var/lib/aide/aide.db.gz)) / 86400 ))

    if [ $DB_AGE_DAYS -le 30 ]; then
        check_pass "AIDE Database" "Current ($DB_DATE, $DB_AGE_DAYS days old)"
    else
        check_warn "AIDE Database" "Outdated ($DB_DATE, $DB_AGE_DAYS days old)"
    fi
elif [ -f /var/lib/aide/aide.db.new.gz ]; then
    check_warn "AIDE Database" "Initialized but not activated"
else
    check_fail "AIDE Database" "Not initialized"
fi

if crontab -l 2>/dev/null | grep -q aide || grep -r "aide" /etc/cron.* 2>/dev/null | grep -v "^#" | grep -q aide; then
    check_pass "AIDE Scheduled Scans" "Configured"
else
    check_warn "AIDE Scheduled Scans" "Not scheduled"
fi

# 1.g Create admin users
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>1.g Create Admin Users</td></tr>" >> "$REPORT_FILE"

WHEEL_USERS=$(grep "^wheel:" /etc/group | cut -d: -f4)
if [ -n "$WHEEL_USERS" ]; then
    check_pass "Admin Users in Wheel Group" "$WHEEL_USERS"
else
    check_fail "Admin Users in Wheel Group" "No users found"
fi

for user in pamsrvadm pamsrvrcn pamdiscovery pamsrvro BMC; do
    if id "$user" &>/dev/null; then
        USER_GROUPS=$(groups "$user" 2>/dev/null | cut -d: -f2)
        echo "<tr><td>ℹ</td><td>User: $user</td><td>Exists - Groups:$USER_GROUPS</td></tr>" >> "$REPORT_FILE"
    else
        echo "<tr><td>ℹ</td><td>User: $user</td><td>Does not exist</td></tr>" >> "$REPORT_FILE"
    fi
done
echo "</table>" >> "$REPORT_FILE"

#=================================================================================
show_progress "Password Policy"
echo "<h2>2. Password Policy</h2><table><tr><th>Status</th><th>Check</th><th>Details</th></tr>" >> "$REPORT_FILE"

# 2.a Password length
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>2.a Password Length</td></tr>" >> "$REPORT_FILE"
if [ "$RHEL_VERSION" -eq 6 ]; then
    MINLEN=$(grep "pam_cracklib" /etc/pam.d/system-auth 2>/dev/null | grep -oP 'minlen=\K[0-9]+')
else
    MINLEN=$(grep "^minlen" /etc/security/pwquality.conf 2>/dev/null | sed 's/.*=[[:space:]]*//' | tr -d '[:space:]')
fi

if [ "$MINLEN" = "8" ]; then
    check_pass "Password Min Length" "$MINLEN characters"
else
    check_fail "Password Min Length" "${MINLEN:-Not set} (should be 8)"
fi

# 2.b Password complexity
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>2.b Password Complexity</td></tr>" >> "$REPORT_FILE"
if [ "$RHEL_VERSION" -eq 6 ]; then
    COMPLEXITY=$(grep "pam_cracklib" /etc/pam.d/system-auth 2>/dev/null)
    if echo "$COMPLEXITY" | grep -q "dcredit" && echo "$COMPLEXITY" | grep -q "ucredit"; then
        check_pass "Password Complexity" "Configured"
    else
        check_fail "Password Complexity" "Not configured"
    fi
else
    DCREDIT=$(grep "^dcredit" /etc/security/pwquality.conf 2>/dev/null | sed 's/.*=[[:space:]]*//' | tr -d '[:space:]')
    UCREDIT=$(grep "^ucredit" /etc/security/pwquality.conf 2>/dev/null | sed 's/.*=[[:space:]]*//' | tr -d '[:space:]')
    OCREDIT=$(grep "^ocredit" /etc/security/pwquality.conf 2>/dev/null | sed 's/.*=[[:space:]]*//' | tr -d '[:space:]')
    LCREDIT=$(grep "^lcredit" /etc/security/pwquality.conf 2>/dev/null | sed 's/.*=[[:space:]]*//' | tr -d '[:space:]')

    COMPLEXITY_OK=true
    [ "$DCREDIT" != "-1" ] && COMPLEXITY_OK=false
    [ "$UCREDIT" != "-1" ] && COMPLEXITY_OK=false
    [ "$OCREDIT" != "-1" ] && COMPLEXITY_OK=false
    [ "$LCREDIT" != "-1" ] && COMPLEXITY_OK=false

    if [ "$COMPLEXITY_OK" = true ]; then
        check_pass "Password Complexity" "Configured"
    else
        check_fail "Password Complexity" "dcredit=$DCREDIT, ucredit=$UCREDIT, ocredit=$OCREDIT, lcredit=$LCREDIT"
    fi
fi

# 2.c Password maximum age
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>2.c Password Maximum Age</td></tr>" >> "$REPORT_FILE"
MAX_DAYS=$(grep "^PASS_MAX_DAYS" /etc/login.defs 2>/dev/null | awk '{print $NF}')
if [ "$MAX_DAYS" = "90" ]; then
    check_pass "Password Max Age" "$MAX_DAYS days"
else
    check_fail "Password Max Age" "${MAX_DAYS:-Not set} (should be 90)"
fi

# Check individual user password expiration
echo "<tr><td colspan='3' style='background:#e8f5e9;font-weight:bold;'>Individual User Password Expiration</td></tr>" >> "$REPORT_FILE"
while IFS=: read -r username _ uid _ _ _ _; do
    if [ "$uid" -ge 1000 ] && [ "$uid" -lt 65534 ]; then
        MAX_DAYS_USER=$(chage -l "$username" 2>/dev/null | grep "Maximum number of days" | awk -F: '{print $2}' | xargs)
        EXPIRES=$(chage -l "$username" 2>/dev/null | grep "Password expires" | awk -F: '{print $2}' | xargs)
        echo "<tr><td>ℹ</td><td>User: $username</td><td>Max age: $MAX_DAYS_USER days, Expires: $EXPIRES</td></tr>" >> "$REPORT_FILE"
    fi
done < /etc/passwd

# 2.d Password minimum age
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>2.d Password Minimum Age</td></tr>" >> "$REPORT_FILE"
MIN_DAYS=$(grep "^PASS_MIN_DAYS" /etc/login.defs 2>/dev/null | awk '{print $NF}')
if [ "$MIN_DAYS" = "1" ]; then
    check_pass "Password Min Age" "$MIN_DAYS day"
else
    check_fail "Password Min Age" "${MIN_DAYS:-Not set} (should be 1)"
fi

# 2.e Password history
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>2.e Password History</td></tr>" >> "$REPORT_FILE"
if grep -q "remember=10" /etc/pam.d/system-auth; then
    check_pass "Password History" "Enabled (remember=10)"
else
    check_fail "Password History" "Not configured"
fi

# 2.f Reversible Encryption
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>2.f Reversible Encryption</td></tr>" >> "$REPORT_FILE"

if grep "pam_unix.so" /etc/pam.d/system-auth 2>/dev/null | grep -q "nullok"; then
    check_fail "Empty Passwords (system-auth)" "Allowed (nullok present)"
else
    check_pass "Empty Passwords (system-auth)" "Disabled"
fi

if grep "pam_unix.so" /etc/pam.d/password-auth 2>/dev/null | grep -q "nullok"; then
    check_fail "Empty Passwords (password-auth)" "Allowed (nullok present)"
else
    check_pass "Empty Passwords (password-auth)" "Disabled"
fi

ENCRYPT_METHOD=$(grep "^ENCRYPT_METHOD" /etc/login.defs 2>/dev/null | awk '{print $NF}')
if [ "$ENCRYPT_METHOD" = "SHA512" ] || [ "$ENCRYPT_METHOD" = "YESCRYPT" ]; then
    check_pass "Password Encryption" "$ENCRYPT_METHOD (secure)"
else
    check_fail "Password Encryption" "${ENCRYPT_METHOD:-Not set} (should be SHA512 or YESCRYPT)"
fi

# 2.g Non-login shell for system accounts
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>2.g Non-login Shell for System Accounts</td></tr>" >> "$REPORT_FILE"

SYSTEM_ACCOUNTS="bin daemon adm lp sync shutdown halt mail operator games ftp nobody"
FAIL_COUNT=0
PASS_COUNT=0

for account in $SYSTEM_ACCOUNTS; do
    if grep "^${account}:" /etc/passwd &>/dev/null; then
        SHELL=$(grep "^${account}:" /etc/passwd | cut -d: -f7)
        if [ "$SHELL" = "/sbin/nologin" ] || [ "$SHELL" = "/usr/sbin/nologin" ] || [ "$SHELL" = "/bin/false" ]; then
            ((PASS_COUNT++))
        else
            check_fail "System Account: $account" "Shell: $SHELL (should be /sbin/nologin)"
            ((FAIL_COUNT++))
        fi
    fi
done

if [ $FAIL_COUNT -eq 0 ]; then
    check_pass "System Accounts Shell" "$PASS_COUNT accounts secured"
fi
echo "</table>" >> "$REPORT_FILE"

#=================================================================================
show_progress "Account Lockout Policy"
echo "<h2>3. Account Lockout Policy</h2><table><tr><th>Status</th><th>Check</th><th>Details</th></tr>" >> "$REPORT_FILE"

# 3.a Lockout Threshold
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>3.a Lockout Threshold</td></tr>" >> "$REPORT_FILE"
if [ "$RHEL_VERSION" -le 7 ]; then
    DENY=$(grep "pam_faillock" /etc/pam.d/system-auth 2>/dev/null | grep -oP 'deny=\K[0-9]+' | head -1)
    if [ -z "$DENY" ]; then
        DENY=$(grep "pam_tally2" /etc/pam.d/system-auth 2>/dev/null | grep -oP 'deny=\K[0-9]+' | head -1)
    fi
else
    DENY=$(grep "^deny" /etc/security/faillock.conf 2>/dev/null | sed 's/.*=[[:space:]]*//' | tr -d '[:space:]')
fi

if [ "$DENY" = "5" ]; then
    check_pass "Lockout Threshold (deny)" "$DENY attempts"
else
    check_warn "Lockout Threshold (deny)" "${DENY:-Not set} (recommended: 5)"
fi

# 3.b Unlock Time
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>3.b Unlock Time</td></tr>" >> "$REPORT_FILE"
if [ "$RHEL_VERSION" -le 7 ]; then
    UNLOCK=$(grep "pam_faillock" /etc/pam.d/system-auth 2>/dev/null | grep -oP 'unlock_time=\K[0-9]+' | head -1)
    if [ -z "$UNLOCK" ]; then
        UNLOCK=$(grep "pam_tally2" /etc/pam.d/system-auth 2>/dev/null | grep -oP 'unlock_time=\K[0-9]+' | head -1)
    fi
else
    UNLOCK=$(grep "^unlock_time" /etc/security/faillock.conf 2>/dev/null | sed 's/.*=[[:space:]]*//' | tr -d '[:space:]')
fi

if [ "$UNLOCK" = "900" ]; then
    check_pass "Unlock Time" "$UNLOCK seconds"
else
    check_warn "Unlock Time" "${UNLOCK:-Not set} (recommended: 900)"
fi

# 3.c Lock Reset Counter
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>3.c Lock Reset Counter</td></tr>" >> "$REPORT_FILE"
if [ "$RHEL_VERSION" -le 7 ]; then
    FAIL_INTERVAL=$(grep "pam_faillock" /etc/pam.d/system-auth 2>/dev/null | grep -oP 'fail_interval=\K[0-9]+' | head -1)
else
    FAIL_INTERVAL=$(grep "^fail_interval" /etc/security/faillock.conf 2>/dev/null | sed 's/.*=[[:space:]]*//' | tr -d '[:space:]')
fi

if [ "$FAIL_INTERVAL" = "1800" ]; then
    check_pass "Lock Reset Counter" "$FAIL_INTERVAL seconds"
else
    check_warn "Lock Reset Counter" "${FAIL_INTERVAL:-Not set} (recommended: 1800)"
fi
echo "</table>" >> "$REPORT_FILE"

#=================================================================================
show_progress "Sudo, SELinux, System Permissions"
echo "<h2>4. Sudo, SELinux, System Permissions</h2><table><tr><th>Status</th><th>Check</th><th>Details</th></tr>" >> "$REPORT_FILE"

# 4.a Disable guest account
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>4.a Disable Guest Account</td></tr>" >> "$REPORT_FILE"
if grep -q "^guest:" /etc/passwd; then
    GUEST_STATUS=$(passwd -S guest 2>/dev/null | awk '{print $2}')
    if [ "$GUEST_STATUS" = "L" ] || [ "$GUEST_STATUS" = "LK" ]; then
        check_pass "Guest Account" "Locked"
    else
        check_fail "Guest Account" "Not locked"
    fi
else
    check_pass "Guest Account" "Does not exist"
fi

# 4.b Deny root SSH login
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>4.b Deny Root SSH Login</td></tr>" >> "$REPORT_FILE"
ROOT_LOGIN=$(grep "^PermitRootLogin" /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}')
if [ -n "$ROOT_LOGIN" ]; then
    echo "<tr><td>ℹ</td><td>Root SSH Login</td><td>$ROOT_LOGIN</td></tr>" >> "$REPORT_FILE"
else
    echo "<tr><td>ℹ</td><td>Root SSH Login</td><td>Not configured (default)</td></tr>" >> "$REPORT_FILE"
fi

# 4.c Limit shutdown access
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>4.c Limit Shutdown Access</td></tr>" >> "$REPORT_FILE"
SHUTDOWN_PERM=$(stat -c '%a' /sbin/shutdown 2>/dev/null)
SUDO_SHUTDOWN=$(grep -E "shutdown|reboot" /etc/sudoers /etc/sudoers.d/* 2>/dev/null | grep -v "^#")

if [ "$SHUTDOWN_PERM" = "700" ]; then
    check_pass "Shutdown Permissions" "700 (root only)"
elif [ -n "$SUDO_SHUTDOWN" ]; then
    check_pass "Shutdown Access" "Controlled via sudo"
else
    check_warn "Shutdown Access" "Permissions: $SHUTDOWN_PERM"
fi

# 4.d Enable sudo logging
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>4.d Enable Sudo Logging</td></tr>" >> "$REPORT_FILE"
if grep -q 'logfile=' /etc/sudoers /etc/sudoers.d/* 2>/dev/null; then
    LOGFILE=$(grep 'logfile=' /etc/sudoers /etc/sudoers.d/* 2>/dev/null | head -1 | sed 's/.*logfile="\([^"]*\)".*/\1/')

    if [ -f "$LOGFILE" ]; then
        LOG_SIZE=$(stat -c '%s' "$LOGFILE" 2>/dev/null)
        LOG_DATE=$(stat -c '%y' "$LOGFILE" 2>/dev/null | cut -d' ' -f1)
        check_pass "Sudo Logging" "Enabled - $LOGFILE ($LOG_SIZE bytes, $LOG_DATE)"
    else
        check_warn "Sudo Logging" "Configured but log file not found: $LOGFILE"
    fi
else
    check_fail "Sudo Logging" "Not configured"
fi

# 4.e Audit SUID/SGID files
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>4.e Audit SUID/SGID Files</td></tr>" >> "$REPORT_FILE"
SUID_OUT=$(bash -c 'find / -path /proc -prune -o -path /sys -prune -o -perm /6000 -type f -exec ls -l {} \; 2>/dev/null' || true)
SUID_COUNT=$(echo "$SUID_OUT" | grep -c . 2>/dev/null || echo 0)
if [ "$SUID_COUNT" -lt 50 ]; then
    check_pass "SUID/SGID Files" "$SUID_COUNT files"
else
    check_warn "SUID/SGID Files" "$SUID_COUNT files (review recommended)"
fi

# 4.f SELinux status
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>4.f SELinux Status</td></tr>" >> "$REPORT_FILE"
safe_run "SELinux Mode" getenforce
if [ $? -eq 0 ] && [ -n "$SAFE_OUT" ]; then
    if [ "$SAFE_OUT" = "Enforcing" ]; then
        check_pass "SELinux Mode" "Enforcing"
    else
        check_fail "SELinux Mode" "$SAFE_OUT (should be Enforcing)"
    fi
fi
echo "</table>" >> "$REPORT_FILE"

#=================================================================================
show_progress "Firewall Configuration"
echo "<h2>5. Firewall Configuration</h2><table><tr><th>Status</th><th>Check</th><th>Details</th></tr>" >> "$REPORT_FILE"

# 5.a Firewall Service Status
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>5.a Firewall Service Status</td></tr>" >> "$REPORT_FILE"
if [ "$RHEL_VERSION" -eq 6 ]; then
    if check_service_active iptables; then
        check_pass "Firewall Service" "iptables active"
    else
        check_fail "Firewall Service" "iptables not active"
    fi
else
    if check_service_active firewalld; then
        check_pass "Firewall Service" "Active"
    else
        check_fail "Firewall Service" "Not active"
    fi
fi

# 5.b Default Zone
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>5.b Default Zone (Inbound Default)</td></tr>" >> "$REPORT_FILE"
if [ "$RHEL_VERSION" -eq 6 ]; then
    IPTABLES_POLICY=$(iptables -L INPUT 2>/dev/null | grep "^Chain INPUT" | awk '{print $4}' | tr -d '()')
    if [ "$IPTABLES_POLICY" = "DROP" ]; then
        check_pass "Default Policy" "DROP (block unless allowed)"
    else
        check_warn "Default Policy" "$IPTABLES_POLICY (recommended: DROP)"
    fi
else
    safe_run "Default Zone" firewall-cmd --get-default-zone
    if [ $? -eq 0 ] && [ -n "$SAFE_OUT" ]; then
        if [ "$SAFE_OUT" = "drop" ]; then
            check_pass "Default Zone" "drop (block unless allowed)"
        else
            check_warn "Default Zone" "$SAFE_OUT (recommended: drop)"
        fi
    fi
fi

# 5.c Outbound Default
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>5.c Outbound Default</td></tr>" >> "$REPORT_FILE"
if [ "$RHEL_VERSION" -eq 6 ]; then
    IPTABLES_OUT_POLICY=$(iptables -L OUTPUT 2>/dev/null | grep "^Chain OUTPUT" | awk '{print $4}' | tr -d '()')
    check_pass "Outbound Policy" "$IPTABLES_OUT_POLICY"
else
    check_pass "Outbound Default" "Allow (firewalld default)"
fi

# 5.d Log Denied
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>5.d Log Dropped Packets</td></tr>" >> "$REPORT_FILE"
if [ "$RHEL_VERSION" -eq 6 ]; then
    if iptables -L 2>/dev/null | grep -q "LOG"; then
        check_pass "Logging" "Configured"
    else
        check_warn "Logging" "Not configured"
    fi
else
    safe_run "Log Dropped Packets" firewall-cmd --get-log-denied
    if [ $? -eq 0 ] && [ -n "$SAFE_OUT" ]; then
        if [ "$SAFE_OUT" = "all" ]; then
            check_pass "Log Dropped Packets" "Enabled (all)"
        else
            check_warn "Log Dropped Packets" "$SAFE_OUT (recommended: all)"
        fi
    fi
fi

# 5.e Open Port List
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>5.e Open Port List, Trusted Sources and Services</td></tr>" >> "$REPORT_FILE"

if [ "$RHEL_VERSION" -eq 6 ]; then
    OPEN_PORTS=$(iptables -L INPUT -n 2>/dev/null | grep ACCEPT | grep -oP 'dpt:\K[0-9]+' | sort -u | tr '\n' ', ' | sed 's/, $//')
    if [ -n "$OPEN_PORTS" ]; then
        echo "<tr><td>ℹ</td><td>Open Ports</td><td>$OPEN_PORTS</td></tr>" >> "$REPORT_FILE"
    else
        echo "<tr><td>ℹ</td><td>Open Ports</td><td>None or all allowed</td></tr>" >> "$REPORT_FILE"
    fi
else
    OPEN_PORTS=$(firewall-cmd --list-ports 2>/dev/null)
    if [ -n "$OPEN_PORTS" ]; then
        echo "<tr><td>ℹ</td><td>Open Ports</td><td>$OPEN_PORTS</td></tr>" >> "$REPORT_FILE"
    else
        echo "<tr><td>ℹ</td><td>Open Ports</td><td>None</td></tr>" >> "$REPORT_FILE"
    fi

    TRUSTED_SOURCES=$(firewall-cmd --zone=trusted --list-sources 2>/dev/null)
    if [ -n "$TRUSTED_SOURCES" ]; then
        echo "<tr><td>ℹ</td><td>Trusted Sources</td><td>$TRUSTED_SOURCES</td></tr>" >> "$REPORT_FILE"
    else
        echo "<tr><td>ℹ</td><td>Trusted Sources</td><td>None</td></tr>" >> "$REPORT_FILE"
    fi

    TRUSTED_SERVICES=$(firewall-cmd --zone=trusted --list-services 2>/dev/null)
    if [ -n "$TRUSTED_SERVICES" ]; then
        echo "<tr><td>ℹ</td><td>Trusted Services</td><td>$TRUSTED_SERVICES</td></tr>" >> "$REPORT_FILE"
    else
        echo "<tr><td>ℹ</td><td>Trusted Services</td><td>None</td></tr>" >> "$REPORT_FILE"
    fi
fi

echo "</table>" >> "$REPORT_FILE"

#=================================================================================
show_progress "Audit Policy"
echo "<h2>6. Audit Policy</h2><table><tr><th>Status</th><th>Check</th><th>Details</th></tr>" >> "$REPORT_FILE"

# 6.a Activate auditd
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>6.a Activate Auditd</td></tr>" >> "$REPORT_FILE"
if check_service_active auditd; then
    check_pass "Auditd Service" "Active"
    safe_run "Audit Rules" auditctl -l
    if [ $? -eq 0 ]; then
        RULE_COUNT=$(echo "$SAFE_OUT" | grep -v "No rules" | wc -l)
        check_pass "Audit Rules" "$RULE_COUNT rules loaded"
    fi
else
    check_fail "Auditd Service" "Not active"
fi

# 6.b Object access
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>6.b Object Access - Audit Sensitive Files</td></tr>" >> "$REPORT_FILE"
if auditctl -l 2>/dev/null | grep -q "shadow_audit" && auditctl -l 2>/dev/null | grep -q "passwd_audit"; then
    RULES_SRC=$(grep -rl "shadow_audit" /etc/audit/rules.d/ 2>/dev/null | head -1 | xargs basename 2>/dev/null)
    check_pass "Object Access Rules" "Configured (shadow_audit + passwd_audit) in ${RULES_SRC:-rules.d}"
else
    check_fail "Object Access Rules" "Missing — add -w /etc/shadow -p wa -k shadow_audit to audit rules"
fi

# 6.c Privilege use
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>6.c Privilege Use - Audit Privileged Commands</td></tr>" >> "$REPORT_FILE"
if auditctl -l 2>/dev/null | grep -q "privileged-actions"; then
    RULES_SRC=$(grep -rl "privileged-actions" /etc/audit/rules.d/ 2>/dev/null | head -1 | xargs basename 2>/dev/null)
    check_pass "Privilege Use Rules" "Configured (privileged-actions) in ${RULES_SRC:-rules.d}"
else
    check_fail "Privilege Use Rules" "Missing — add -w /usr/bin/sudo -p x -k privileged-actions to audit rules"
fi

# 6.d System events
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>6.d System Events - Kernel Modules and Boot</td></tr>" >> "$REPORT_FILE"
if auditctl -l 2>/dev/null | grep -q "modules"; then
    RULES_SRC=$(grep -rl "modules" /etc/audit/rules.d/ 2>/dev/null | head -1 | xargs basename 2>/dev/null)
    check_pass "System Events Rules" "Configured (modules) in ${RULES_SRC:-rules.d}"
else
    check_fail "System Events Rules" "Missing — add -w /usr/sbin/insmod -p x -k modules to audit rules"
fi

# 6.e Protect audit logs
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>6.e Protect Audit Logs</td></tr>" >> "$REPORT_FILE"
if [ -f /var/log/audit/audit.log ]; then
    AUDIT_PERM=$(stat -c '%a' /var/log/audit/audit.log)
    AUDIT_OWNER=$(stat -c '%U:%G' /var/log/audit/audit.log)
    if [ "$AUDIT_PERM" = "600" ] && [ "$AUDIT_OWNER" = "root:root" ]; then
        check_pass "Audit Log Permissions" "600 root:root (secure)"
    else
        check_fail "Audit Log Permissions" "$AUDIT_PERM $AUDIT_OWNER (should be 600 root:root)"
    fi
else
    check_fail "Audit Log File" "Not found"
fi
echo "</table>" >> "$REPORT_FILE"

#=================================================================================
show_progress "Remote Access (SSH)"
echo "<h2>7. Remote Access (SSH)</h2><table><tr><th>Status</th><th>Check</th><th>Details</th></tr>" >> "$REPORT_FILE"

# 7.a SSH status
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>7.a SSH Status</td></tr>" >> "$REPORT_FILE"
if check_service_active sshd; then
    check_pass "SSH Service" "Active"
else
    check_fail "SSH Service" "Not active"
fi

# 7.b Root login
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>7.b Root Login</td></tr>" >> "$REPORT_FILE"
ROOT_SSH=$(grep "^PermitRootLogin" /etc/ssh/sshd_config 2>/dev/null | awk '{print $NF}')
if [ -n "$ROOT_SSH" ]; then
    echo "<tr><td>ℹ</td><td>Root SSH Login</td><td>$ROOT_SSH</td></tr>" >> "$REPORT_FILE"
else
    echo "<tr><td>ℹ</td><td>Root SSH Login</td><td>Not configured (default)</td></tr>" >> "$REPORT_FILE"
fi

# 7.c Authentication
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>7.c Authentication</td></tr>" >> "$REPORT_FILE"

PUBKEY_AUTH=$(grep "^PubkeyAuthentication" /etc/ssh/sshd_config 2>/dev/null | awk '{print $NF}')
if [ -n "$PUBKEY_AUTH" ]; then
    echo "<tr><td>ℹ</td><td>PubkeyAuthentication</td><td>$PUBKEY_AUTH</td></tr>" >> "$REPORT_FILE"
else
    echo "<tr><td>ℹ</td><td>PubkeyAuthentication</td><td>Not configured (default: yes)</td></tr>" >> "$REPORT_FILE"
fi

PASS_AUTH=$(grep "^PasswordAuthentication" /etc/ssh/sshd_config 2>/dev/null | awk '{print $NF}')
if [ "$PASS_AUTH" = "yes" ]; then
    check_pass "Password Authentication" "Enabled"
elif [ "$PASS_AUTH" = "no" ]; then
    check_warn "Password Authentication" "Disabled (key-based only)"
else
    check_pass "Password Authentication" "Not configured (default: yes)"
fi

# 7.e Session TimeOut
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>7.e Session TimeOut</td></tr>" >> "$REPORT_FILE"
TIMEOUT=$(grep "^ClientAliveInterval" /etc/ssh/sshd_config 2>/dev/null | awk '{print $NF}')
if [ -n "$TIMEOUT" ]; then
    check_pass "SSH Timeout" "$TIMEOUT seconds"
else
    check_fail "SSH Timeout" "Not configured"
fi

# 7.d SSH access control
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>7.d SSH Access Control - Access by IP</td></tr>" >> "$REPORT_FILE"
SSH_ACCESS_METHOD=""

# Method 1: hosts.allow
if [ -f /etc/hosts.allow ] && grep -q "sshd" /etc/hosts.allow; then
    SSH_ACCESS_METHOD="hosts.allow: $(grep sshd /etc/hosts.allow | grep -v ^# | head -1)"
fi

# Method 2: firewalld rich rules
if [ -z "$SSH_ACCESS_METHOD" ] && command -v firewall-cmd &>/dev/null; then
    FW_SSH=$(firewall-cmd --list-rich-rules 2>/dev/null | grep -i "port.*22\|service.*ssh")
    [ -n "$FW_SSH" ] && SSH_ACCESS_METHOD="firewalld rich rule: $FW_SSH"
fi

# Method 3: sshd_config AllowUsers with IP
if [ -z "$SSH_ACCESS_METHOD" ]; then
    ALLOW_USERS=$(grep "^AllowUsers" /etc/ssh/sshd_config 2>/dev/null | grep "@")
    [ -n "$ALLOW_USERS" ] && SSH_ACCESS_METHOD="sshd AllowUsers: $ALLOW_USERS"
fi

if [ -n "$SSH_ACCESS_METHOD" ]; then
    check_pass "SSH Access Control" "$SSH_ACCESS_METHOD"
else
    check_info "SSH Access Control" "Not configured via hosts.allow / firewalld / AllowUsers — may be handled externally (PAM, cloud SG, network ACL)"
fi
echo "</table>" >> "$REPORT_FILE"

#=================================================================================
show_progress "Service and Protocols"
echo "<h2>8. Service and Protocols</h2><table><tr><th>Status</th><th>Check</th><th>Details</th></tr>" >> "$REPORT_FILE"

# 8.a Disable telnet
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>8.a Disable Telnet</td></tr>" >> "$REPORT_FILE"
if [ "$RHEL_VERSION" -eq 6 ]; then
    if check_service_enabled telnet; then
        check_fail "Telnet Service" "Enabled"
    else
        check_pass "Telnet Service" "Disabled"
    fi
else
    if check_service_enabled telnet.socket; then
        check_fail "Telnet Service" "Enabled"
    else
        check_pass "Telnet Service" "Disabled"
    fi
fi

# 8.b Disable NFS
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>8.b Disable NFS</td></tr>" >> "$REPORT_FILE"
if [ "$RHEL_VERSION" -eq 6 ]; then
    if check_service_enabled nfs; then
        check_fail "NFS Service" "Enabled"
    else
        check_pass "NFS Service" "Disabled"
    fi
else
    if check_service_enabled nfs-server; then
        check_fail "NFS Service" "Enabled"
    else
        check_pass "NFS Service" "Disabled"
    fi
fi

# 8.c Disable Avahi and CUPS
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>8.c Disable Avahi and CUPS</td></tr>" >> "$REPORT_FILE"
if check_service_enabled avahi-daemon; then
    check_fail "Avahi Service" "Enabled"
else
    check_pass "Avahi Service" "Disabled"
fi

if check_service_enabled cups; then
    check_fail "CUPS Service" "Enabled"
else
    check_pass "CUPS Service" "Disabled"
fi

# 8.d Disable IPv6
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>8.d Disable IPv6</td></tr>" >> "$REPORT_FILE"
if [ -f /proc/sys/net/ipv6/conf/all/disable_ipv6 ]; then
    IPV6_DISABLED=$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null)
    if [ "$IPV6_DISABLED" = "1" ]; then
        check_pass "IPv6" "Disabled"
    else
        check_warn "IPv6" "Enabled (recommended: disabled)"
    fi
else
    check_pass "IPv6" "Disabled (kernel level)"
fi
echo "</table>" >> "$REPORT_FILE"

#=================================================================================
show_progress "Logging & Log Rotation"
echo "<h2>9. Logging & Log Rotation</h2><table><tr><th>Status</th><th>Check</th><th>Details</th></tr>" >> "$REPORT_FILE"

# 9.a Logging Status
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>9.a Logging Status</td></tr>" >> "$REPORT_FILE"
if check_service_active rsyslog; then
    check_pass "Rsyslog Service" "Active"
else
    check_fail "Rsyslog Service" "Not active"
fi

# 9.b Activate Log Rotation
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>9.b Activate Log Rotation</td></tr>" >> "$REPORT_FILE"
if [ -f /etc/logrotate.conf ]; then
    ROTATE_FREQ=$(grep -E "^(daily|weekly|monthly)" /etc/logrotate.conf | head -1)
    ROTATE_COUNT=$(grep "^rotate" /etc/logrotate.conf | awk '{print $2}')
    LOGROTATE_D=$(ls /etc/logrotate.d/ 2>/dev/null | wc -l)
    check_pass "Log Rotation" "Configured — ${ROTATE_FREQ:-weekly}, rotate ${ROTATE_COUNT:-4}, ${LOGROTATE_D} app configs in /etc/logrotate.d/"
else
    check_fail "Log Rotation" "/etc/logrotate.conf not found"
fi

# 9.c Protect log files
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>9.c Protect Log Files</td></tr>" >> "$REPORT_FILE"
if [ -f /var/log/secure ]; then
    SECURE_PERM=$(stat -c '%a' /var/log/secure)
    if [ "$SECURE_PERM" = "600" ]; then
        check_pass "Log Permissions" "Secure (600)"
    else
        check_warn "Log Permissions" "$SECURE_PERM (recommended: 600)"
    fi
fi
echo "</table>" >> "$REPORT_FILE"

#=================================================================================
show_progress "Disk Encryption"
echo "<h2>10. Disk Encryption</h2><table><tr><th>Status</th><th>Check</th><th>Details</th></tr>" >> "$REPORT_FILE"

# 10.a ENABLE LUKS
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>10.a ENABLE LUKS</td></tr>" >> "$REPORT_FILE"
if command -v cryptsetup &>/dev/null; then
    LUKS_COUNT=$(lsblk -f 2>/dev/null | grep crypto_LUKS | wc -l)
    if [ $LUKS_COUNT -gt 0 ]; then
        echo "<tr><td>ℹ</td><td>LUKS Encryption</td><td>$LUKS_COUNT device(s) encrypted</td></tr>" >> "$REPORT_FILE"
    else
        echo "<tr><td>ℹ</td><td>LUKS Encryption</td><td>Not detected</td></tr>" >> "$REPORT_FILE"
    fi
else
    echo "<tr><td>ℹ</td><td>LUKS Encryption</td><td>cryptsetup not installed</td></tr>" >> "$REPORT_FILE"
fi

# 10.b TPM
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>10.b Trusted Platform Module (TPM)</td></tr>" >> "$REPORT_FILE"
if [ -e /dev/tpm0 ]; then
    check_pass "TPM Device" "Present"
else
    check_warn "TPM Device" "Not found"
fi
echo "</table>" >> "$REPORT_FILE"

#=================================================================================
show_progress "Infrastructure (INFRA)"
echo "<h2>11. Infrastructure (INFRA)</h2><table><tr><th>Status</th><th>Check</th><th>Details</th></tr>" >> "$REPORT_FILE"

# 11.a SNMP Service
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>11.a SNMP Service</td></tr>" >> "$REPORT_FILE"
if check_service_active snmpd; then
    echo "<tr><td>ℹ</td><td>SNMP Service</td><td>Active</td></tr>" >> "$REPORT_FILE"
else
    echo "<tr><td>ℹ</td><td>SNMP Service</td><td>Not active</td></tr>" >> "$REPORT_FILE"
fi

# 11.b SNMP Configuration
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>11.b SNMP Configuration</td></tr>" >> "$REPORT_FILE"

if [ -f /etc/snmp/snmpd.conf ]; then
    # rocommunity
    ROCOMMUNITY=$(grep "^rocommunity" /etc/snmp/snmpd.conf 2>/dev/null | head -1 | awk '{print $2}')
    if [ -n "$ROCOMMUNITY" ]; then
        echo "<tr><td>ℹ</td><td>SNMP rocommunity</td><td>$ROCOMMUNITY</td></tr>" >> "$REPORT_FILE"
    else
        echo "<tr><td>ℹ</td><td>SNMP rocommunity</td><td>Not configured</td></tr>" >> "$REPORT_FILE"
    fi

    # syslocation
    SYSLOCATION=$(grep "^syslocation" /etc/snmp/snmpd.conf 2>/dev/null | sed 's/^syslocation[[:space:]]*//')
    if [ -n "$SYSLOCATION" ]; then
        echo "<tr><td>ℹ</td><td>SNMP syslocation</td><td>$SYSLOCATION</td></tr>" >> "$REPORT_FILE"
    else
        echo "<tr><td>ℹ</td><td>SNMP syslocation</td><td>Not configured</td></tr>" >> "$REPORT_FILE"
    fi

    # syscontact
    SYSCONTACT=$(grep "^syscontact" /etc/snmp/snmpd.conf 2>/dev/null | sed 's/^syscontact[[:space:]]*//')
    if [ -n "$SYSCONTACT" ]; then
        echo "<tr><td>ℹ</td><td>SNMP syscontact</td><td>$SYSCONTACT</td></tr>" >> "$REPORT_FILE"
    else
        echo "<tr><td>ℹ</td><td>SNMP syscontact</td><td>Not configured</td></tr>" >> "$REPORT_FILE"
    fi
else
    echo "<tr><td>ℹ</td><td>SNMP Configuration</td><td>/etc/snmp/snmpd.conf not found</td></tr>" >> "$REPORT_FILE"
fi

# 11.c Backup and Security Agents
echo "<tr><td colspan='3' style='background:#e3f2fd;font-weight:bold;'>11.c Backup and Security Agents</td></tr>" >> "$REPORT_FILE"

# Rubrik Agent
if check_service_active rubrik; then
    echo "<tr><td>ℹ</td><td>Rubrik Agent</td><td>Active</td></tr>" >> "$REPORT_FILE"
elif pgrep -f rubrik &>/dev/null; then
    echo "<tr><td>ℹ</td><td>Rubrik Agent</td><td>Running (process detected)</td></tr>" >> "$REPORT_FILE"
else
    echo "<tr><td>ℹ</td><td>Rubrik Agent</td><td>Not active</td></tr>" >> "$REPORT_FILE"
fi

# Cortex XDR Agent
CORTEX_STATUS="Not active"
CYTOOL_VERSION=""
if check_service_active cytool; then
    CORTEX_STATUS="Active"
elif pgrep -f "cortex|cytool" &>/dev/null; then
    CORTEX_STATUS="Running (process detected)"
elif [ -x /opt/traps/bin/cytool ]; then
    # Check if cytool can query status
    CYTOOL_OUTPUT=$(/opt/traps/bin/cytool status 2>/dev/null)
    if [ $? -eq 0 ]; then
        CORTEX_STATUS="Installed and responding"
        CYTOOL_VERSION=$(echo "$CYTOOL_OUTPUT" | grep -i "agent version" | awk -F: '{print $2}' | xargs)
        [ -z "$CYTOOL_VERSION" ] && CYTOOL_VERSION=$(echo "$CYTOOL_OUTPUT" | grep -i "^version" | awk '{print $2}' | xargs)
    else
        CORTEX_STATUS="Installed but not responding"
    fi
fi

if [ -n "$CYTOOL_VERSION" ]; then
    echo "<tr><td>ℹ</td><td>Cortex XDR Agent</td><td>$CORTEX_STATUS - Version: $CYTOOL_VERSION</td></tr>" >> "$REPORT_FILE"
else
    echo "<tr><td>ℹ</td><td>Cortex XDR Agent</td><td>$CORTEX_STATUS</td></tr>" >> "$REPORT_FILE"
fi

# Remote Logging Configuration
REMOTE_LOG=$(grep -E 'action\(type="omfwd".*Target="(devorelay-gcp\.corp\.hibank\.co\.id|192\.168\.120\.155)".*Port="13006".*Protocol="tcp"\)' /etc/rsyslog.conf /etc/rsyslog.d/*.conf 2>/dev/null)
if [ -n "$REMOTE_LOG" ]; then
    TARGET=$(echo "$REMOTE_LOG" | grep -oP 'Target="\K[^"]+' | head -1)
    PORT=$(echo "$REMOTE_LOG" | grep -oP 'Port="\K[^"]+' | head -1)
    echo "<tr><td>ℹ</td><td>Remote Logging</td><td>Configured - Target: $TARGET, Port: $PORT</td></tr>" >> "$REPORT_FILE"
else
    echo "<tr><td>ℹ</td><td>Remote Logging</td><td>Not configured</td></tr>" >> "$REPORT_FILE"
fi

echo "</table>" >> "$REPORT_FILE"

#=================================================================================
# Summary
printf "\r%80s\r" " " >&2
echo "Generating summary..." >&2
TOTAL=$((PASS + FAIL + WARN + ERROR))
if [ $TOTAL -gt 0 ]; then
    SCORE=$((PASS * 100 / TOTAL))
else
    SCORE=0
fi

cat >> "$REPORT_FILE" << EOF
<h2>Summary</h2>
<div class="summary">
    <div class="summary-box pass-box">
        <h3>$PASS</h3>
        <p>PASSED</p>
    </div>
    <div class="summary-box fail-box">
        <h3>$FAIL</h3>
        <p>FAILED</p>
    </div>
    <div class="summary-box warn-box">
        <h3>$WARN</h3>
        <p>WARNINGS</p>
    </div>
    <div class="summary-box" style="background:#f3e5f5;border:2px solid #9c27b0;">
        <h3>$ERROR</h3>
        <p>ERRORS</p>
    </div>
    <div class="summary-box score-box">
        <h3>$SCORE%</h3>
        <p>COMPLIANCE SCORE</p>
    </div>
</div>

<div class="header-info">
    <p><strong>Report File:</strong> $REPORT_FILE</p>
    <p><strong>Total Checks:</strong> $TOTAL</p>
    <p><strong>RHEL Version:</strong> $RHEL_VERSION</p>
</div>

</div>
</body>
</html>
EOF

echo "========================================================================="
echo "RHEL Hardening Audit Report Generated (RHEL $RHEL_VERSION)"
echo "========================================================================="
echo "Report saved to: $REPORT_FILE"
echo ""
echo "Summary:"
echo "  PASSED:   $PASS"
echo "  FAILED:   $FAIL"
echo "  WARNINGS: $WARN"
echo "  ERRORS:   $ERROR"
echo "  SCORE:    $SCORE%"
echo ""
echo "Open report with: firefox $REPORT_FILE"
echo "========================================================================="

if [ $FAIL -gt 0 ]; then
    exit 1
else
    exit 0
fi
