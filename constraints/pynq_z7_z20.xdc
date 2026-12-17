# =============================================================================
# pynq_z7_z20.xdc — Constraints Zybo Z7-20 (xc7z020clg400-1)
# =============================================================================
# Pin assignments y timing para SpectraCore-Z7.
#
# Nota: en este diseño, prácticamente todas las interfaces van vía AXI interno
# a través del PS7 (Zynq ARM). Las únicas señales externas opcionales son LEDs
# de status para debug visual.
#
# Clock: generado por PS7 FCLK_CLK0 → no requiere create_clock aquí
# (viene del BD y el tool lo propaga).
# =============================================================================

# -----------------------------------------------------------------------------
# User LEDs (status visual)
# -----------------------------------------------------------------------------
# LED0 — busy
set_property -dict { PACKAGE_PIN M14  IOSTANDARD LVCMOS33 } [get_ports { led[0] }]
# LED1 — done (latched)
set_property -dict { PACKAGE_PIN M15  IOSTANDARD LVCMOS33 } [get_ports { led[1] }]
# LED2 — frame_count[0] (toggles con cada FFT)
set_property -dict { PACKAGE_PIN G14  IOSTANDARD LVCMOS33 } [get_ports { led[2] }]
# LED3 — heartbeat (contador lento para confirmar clk vivo)
set_property -dict { PACKAGE_PIN D18  IOSTANDARD LVCMOS33 } [get_ports { led[3] }]

# -----------------------------------------------------------------------------
# User buttons (opcional: soft reset manual)
# -----------------------------------------------------------------------------
# BTN0 — forzar start_pulse en hardware (debug)
# set_property -dict { PACKAGE_PIN K18  IOSTANDARD LVCMOS33 } [get_ports { btn[0] }]

# -----------------------------------------------------------------------------
# Timing exceptions
# -----------------------------------------------------------------------------
# La FSM del FFT y la BRAM del spectrum operan en el mismo clk de 100MHz
# (FCLK_CLK0), así que no hay CDC. Los caminos AXI son stateless y validados
# por el propio AXI SmartConnect.

# No set_false_path ni asynchronous paths — todo es single-domain.
