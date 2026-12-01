[Unit]
Description=asrctl: GigaAM ASR API server (__PROFILE__)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=__UPSTREAM__
EnvironmentFile=__CANON__
ExecStart=__VENV__/bin/python api.py
Restart=on-failure
RestartSec=5
StandardOutput=append:__LOGDIR__/service.log
StandardError=append:__LOGDIR__/service.log

[Install]
WantedBy=default.target
