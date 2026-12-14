import dataclasses
import sys
import iosinstall.config as cfg

cfg.CONFIG = dataclasses.replace(
    cfg.CONFIG,
    app=dataclasses.replace(
        cfg.CONFIG.app,
        name='Aetheric Installer',
        logo='https://cdn.troojin.com/aetheric/icon.png',
        data_directory='.aetheric-installer',
    ),
    single_app=dataclasses.replace(
        cfg.CONFIG.single_app,
        latest='https://cdn.troojin.com/aetheric/ios.json',
        cdn='https://cdn.troojin.com/aetheric/',
    ),
)

from iosinstall.main import main

sys.exit(main(sys.argv[1:]))
