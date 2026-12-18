'use strict';
const AssistantLayout = {
  sidebar: () => matchMedia('(min-width: 840px) and (orientation: landscape)'),
  compactTools(){
    const font=parseFloat(getComputedStyle(document.documentElement).fontSize);
    return innerWidth>innerHeight||innerHeight<Math.max(540,32*font);
  },
  limits(){
    const scale=Math.max(1,parseFloat(getComputedStyle(document.documentElement).fontSize)/17);
    return {main:560*scale,right:360*scale};
  },
  reserveRight(app,open){
    const {main,right}=this.limits(),width=app.clientWidth;
    return open&&width-Math.min(336,Math.max(280,width*.29))<main+right+12;
  },
  canDock(container){
    const {main,right}=this.limits();
    return container.clientWidth>=main+right+12;
  },
  singlePane(menu) {
    return innerWidth < Math.max(600, parseFloat(getComputedStyle(menu).fontSize) * 36);
  }
};
