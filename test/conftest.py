# -*- coding: utf-8 -*-
"""
Centro Logístico de Simulação Meteorológica
Copyright (c) 1995-2026, Instituto de Controle do Espaço Aéreo

conftest
configuração comum da suíte de testes

2026.nov  mlabru  initial version: isola a suíte do cls.env da máquina
"""
# < imports >──────────────────────────────────────────────────────────────────────────

# python library
import os

# < ambiente cls >─────────────────────────────────────────────────────────────────────

# a suíte não depende do cls.env de quem a roda (~/.config/cls/cls.env): os
# scripts shell testados herdam este ambiente e não carregam nada de lá
os.environ["CLS_ENV_FILE"] = os.devnull

# < the end >──────────────────────────────────────────────────────────────────────────
