import QtQuick 2.0
import calamares.slideshow 1.0

Presentation {
    id: presentation

    Slide {
        Rectangle {
            anchors.fill: parent
            color: "#07090c"
            Text {
                anchors.centerIn: parent
                horizontalAlignment: Text.AlignHCenter
                color: "#e8eaed"
                font.pixelSize: 22
                text: "Installing BrenduhNet OS...\n\nAfter the restart, the first boot sets up your server.\nIt downloads your chosen software, so keep it connected to the network."
            }
        }
    }
}
