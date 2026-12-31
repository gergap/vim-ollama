#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-CopyrightText: 2025 Gerhard Gappmeier <gappy1502@gmx.net>
#
# This class is used by the other Vim-Ollama python scripts
# to trace debug info to file and severe errors also to console.
# This way we can generate model-agnostic conversations.
import os
import logging
import stat
from logging.handlers import RotatingFileHandler


class _PrivateLogHandler(RotatingFileHandler):
    def _open(self):
        def private_open(path, flags):
            fd = os.open(path, flags | getattr(os, "O_NOFOLLOW", 0), 0o600)
            try:
                info = os.fstat(fd)
                if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                    raise OSError("invalid log file")
                if hasattr(os, "fchmod"):
                    os.fchmod(fd, 0o600)
                return fd
            except OSError:
                os.close(fd)
                raise

        return open(self.baseFilename, self.mode, encoding=self.encoding, opener=private_open)


class OllamaLogger:
    ERROR = logging.ERROR
    WARNING = logging.WARNING
    INFO = logging.INFO
    DEBUG = logging.DEBUG

    def __init__(self, log_dir=None, log_filename='ollama.log', log_level=logging.ERROR):
        # Create a logger
        self.logger = logging.Logger(__name__)
        self.logger.propagate = False
        self.logger.setLevel(log_level)

        # Attempt to create a log directory and set up file logging
        self.fh = None  # File handler

        try:
            if log_dir is None:
                log_dir = os.path.expanduser("~/.cache/vim-ollama/logs")
            os.makedirs(log_dir, mode=0o700, exist_ok=True)
            info = os.lstat(log_dir)
            if not stat.S_ISDIR(info.st_mode) or (hasattr(os, "getuid") and
                    (info.st_uid != os.getuid() or info.st_mode & 0o077)):
                raise OSError("log directory must be private")
            if os.path.basename(log_filename) != log_filename:
                raise OSError("log filename must be a basename")

            log_path = os.path.join(log_dir, log_filename)
            fh = _PrivateLogHandler(log_path, maxBytes=5*1024*1024, backupCount=2)
            fh.setLevel(log_level)

            # Create a logging format for the file handler
            formatter = logging.Formatter('%(asctime)s - %(name)s - %(levelname)s - %(message)s')
            fh.setFormatter(formatter)

            # Add the file handler to the logger
            self.logger.addHandler(fh)
            self.fh = fh
        except (OSError, PermissionError) as e:
            pass
            # File logging will be skipped

        # Set up a console handler with a higher log level
        ch = logging.StreamHandler()
        ch.setLevel(logging.ERROR)  # Only trace errors to console

        # Create a logging format for the console handler
        console_formatter = logging.Formatter('%(asctime)s - %(name)s - %(levelname)s - %(message)s')
        ch.setFormatter(console_formatter)

        # Add the console handler to the logger
        self.logger.addHandler(ch)

    def setLevel(self, level):
        self.logger.disabled = level == 0
        self.logger.setLevel(level)
        if self.fh:
            self.fh.setLevel(level)

    def error(self, message):
        """Log an error message."""
        self.logger.error(message)

    def info(self, message):
        """Log an info message."""
        self.logger.info(message)

    def warning(self, message):
        """Log a warning message."""
        self.logger.warning(message)

    def debug(self, message):
        """Log a debug message."""
        self.logger.debug(message)
