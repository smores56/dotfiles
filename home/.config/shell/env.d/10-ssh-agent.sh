# smortress's sudo gate signs through this machine's ssh-agent (design #767),
# so every shell needs the agent's socket. The systemd user unit binds a fixed
# path, because the daemon does not share the shell's environment. Exported only
# when the socket exists and the shell inherited no agent: inside an ssh session
# that forwarded an agent, the inherited SSH_AUTH_SOCK is the one that works.
_ssh_agent_sock=$HOME/.local/state/ssh/agent.sock
if [ -z "${SSH_AUTH_SOCK-}" ] && [ -S "$_ssh_agent_sock" ]; then
    SSH_AUTH_SOCK=$_ssh_agent_sock
    export SSH_AUTH_SOCK
fi
unset _ssh_agent_sock
